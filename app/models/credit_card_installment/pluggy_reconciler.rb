# frozen_string_literal: true

# Reconciles Pluggy-synced credit card installment entries into CreditCardInstallment
# plans, separating already-billed/paid installments from future/unpaid ones based on
# credit card bill payments.
class CreditCardInstallment::PluggyReconciler
  AMOUNT_TOLERANCE = BigDecimal("1.00")
  MIN_PREFIX_MATCH_LENGTH = 10
  TIMELINE_TOLERANCE_DAYS = 45
  DUPLICATE_INSTALLMENT_WINDOW_DAYS = 15
  PAYMENT_NAME_PATTERN = /\b(pagamento|pagto|payment|fatura)\b/i

  def initialize(account, as_of: Date.current)
    @account = account
    @as_of = as_of.to_date
  end

  def reconcile!
    return [] unless @account&.credit_card?

    pluggy_entries = @account.entries
      .where(entryable_type: "Transaction", source: "pluggy")
      .where("entries.amount > 0")
      .includes(:entryable)
      .order(date: :asc, id: :asc)
      .to_a

    existing_plans = @account.credit_card_installments
      .where("external_reference LIKE 'pluggy:%'")
      .to_a

    return [] if pluggy_entries.empty? && existing_plans.empty?

    last_payment_date = compute_last_payment_date
    items = parse_items(pluggy_entries)
    clusters = cluster_items(items)
    desired_plans = build_desired_plans(clusters, last_payment_date)

    persist_plans!(desired_plans, existing_plans)
  end

  private
    def compute_last_payment_date
      payment_entries = @account.entries
        .where(entryable_type: "Transaction")
        .where("entries.amount < 0 AND entries.date <= ?", @as_of)

      transfer_payment_date = payment_entries
        .joins("INNER JOIN transfers ON transfers.inflow_transaction_id = entries.entryable_id")
        .maximum(:date)

      named_payment_date = payment_entries
        .select(:date, :name)
        .filter_map { |e| e.date if e.name.to_s.match?(PAYMENT_NAME_PATTERN) }
        .max

      [ transfer_payment_date, named_payment_date ].compact.max
    end

    def parse_items(pluggy_entries)
      items = pluggy_entries.filter_map do |entry|
        pluggy_meta = entry.transaction&.extra&.dig("pluggy")
        meta = if pluggy_meta.present?
          {
            "installmentNumber" => pluggy_meta["installment_number"],
            "totalInstallments" => pluggy_meta["total_installments"],
            "billPostDate" => pluggy_meta["bill_post_date"]
          }
        end

        info = CreditCardInstallment.extract_installment_info(name: entry.name, pluggy_metadata: meta)
        next unless info

        effective_date = [ entry.date.to_date, info[:bill_post_date] ].compact.max
        clean_label = entry.name.to_s.gsub(CreditCardInstallment::INSTALLMENT_PATTERN, "").squish.presence || entry.name.to_s.strip
        normalized_label = clean_label.downcase.gsub(/\s+/, " ").strip

        {
          entry: entry,
          current: info[:current],
          total: info[:total],
          effective_date: effective_date,
          amount: entry.amount.to_d,
          clean_label: clean_label,
          normalized_label: normalized_label
        }
      end

      items.sort_by { |item| [ item[:effective_date], item[:current], item[:entry].id ] }
    end

    def cluster_items(items)
      clusters = []

      items.each do |item|
        cluster = clusters.find { |candidate| cluster_matches?(candidate, item) }
        if cluster
          add_item_to_cluster(cluster, item)
        else
          clusters << {
            total: item[:total],
            normalized_labels: [ item[:normalized_label] ],
            ref_amount: item[:amount],
            items: [ item ]
          }
        end
      end

      clusters
    end

    def cluster_matches?(cluster, item)
      return false unless cluster[:total] == item[:total]
      return false unless labels_match?(cluster[:normalized_labels], item[:normalized_label])
      return false unless (item[:amount] - cluster[:ref_amount]).abs <= AMOUNT_TOLERANCE

      same_num_conflict = cluster[:items].any? do |existing|
        existing[:current] == item[:current] &&
          (existing[:effective_date] - item[:effective_date]).abs > DUPLICATE_INSTALLMENT_WINDOW_DAYS
      end
      return false if same_num_conflict

      ref = cluster[:items].min_by { |existing| (existing[:current] - item[:current]).abs }
      expected_date = ref[:effective_date].advance(months: item[:current] - ref[:current])
      (item[:effective_date] - expected_date).abs <= TIMELINE_TOLERANCE_DAYS
    end

    def add_item_to_cluster(cluster, item)
      cluster[:items] << item
      unless cluster[:normalized_labels].include?(item[:normalized_label])
        cluster[:normalized_labels] << item[:normalized_label]
      end
      # Prefer non-first installment amounts as reference so 1st-installment cent rounding doesn't drift.
      cluster[:ref_amount] = item[:amount] if item[:current] > 1 || cluster[:items].size == 1
    end

    def labels_match?(cluster_labels, candidate_label)
      cluster_labels.any? do |label|
        next true if label == candidate_label

        min_len = [ label.length, candidate_label.length ].min
        min_len >= MIN_PREFIX_MATCH_LENGTH && (label.start_with?(candidate_label) || candidate_label.start_with?(label))
      end
    end

    def build_desired_plans(clusters, last_payment_date)
      used_ext_refs = {}

      clusters.map do |cluster|
        paid_items, unpaid_items = cluster[:items].partition { |item| paid_date?(item[:effective_date], last_payment_date) }

        canonical_label = cluster[:items].max_by { |i| i[:clean_label].length }[:clean_label]
        first_item = cluster[:items].min_by { |i| [ i[:current], i[:effective_date] ] }
        origin_month = first_item[:effective_date].advance(months: -(first_item[:current] - 1)).strftime("%Y-%m")

        state = compute_plan_state(paid_items, unpaid_items, last_payment_date)
        base_ext_ref = "pluggy:#{canonical_label.downcase}:#{cluster[:total]}:#{state[:installment_amount].round(0).to_i}:#{origin_month}"
        ext_ref = unique_ext_ref(base_ext_ref, used_ext_refs)

        state.merge(
          name: canonical_label[0..254],
          total_installments: cluster[:total],
          external_reference: ext_ref,
          cluster_entry_ids: cluster[:items].map { |i| i[:entry].id }
        )
      end
    end

    def compute_plan_state(paid_items, unpaid_items, last_payment_date)
      if unpaid_items.any?
        next_item = unpaid_items.min_by { |i| [ i[:current], i[:effective_date] ] }
        return {
          status: "active",
          current_installment: next_item[:current],
          first_bill_date: next_item[:effective_date],
          installment_amount: next_item[:amount],
          source_entry: next_item[:entry]
        }
      end

      last_paid = paid_items.max_by { |i| [ i[:current], i[:effective_date] ] }
      if last_paid[:current] >= last_paid[:total]
        return {
          status: "completed",
          current_installment: last_paid[:total],
          first_bill_date: last_paid[:effective_date],
          installment_amount: last_paid[:amount],
          source_entry: last_paid[:entry]
        }
      end

      # Bank does not emit future installments: project forward until the next unpaid month.
      next_num = last_paid[:current] + 1
      next_date = last_paid[:effective_date].advance(months: 1)
      while next_num <= last_paid[:total] && paid_date?(next_date, last_payment_date)
        next_num += 1
        next_date = next_date.advance(months: 1)
      end

      if next_num > last_paid[:total]
        {
          status: "completed",
          current_installment: last_paid[:total],
          first_bill_date: last_paid[:effective_date].advance(months: last_paid[:total] - last_paid[:current]),
          installment_amount: last_paid[:amount],
          source_entry: last_paid[:entry]
        }
      else
        {
          status: "active",
          current_installment: next_num,
          first_bill_date: next_date,
          installment_amount: last_paid[:amount],
          source_entry: last_paid[:entry]
        }
      end
    end

    def paid_date?(effective_date, last_payment_date)
      if last_payment_date.present?
        effective_date <= last_payment_date
      else
        effective_date < @as_of.beginning_of_month
      end
    end

    def unique_ext_ref(base_ext_ref, used_ext_refs)
      count = used_ext_refs[base_ext_ref].to_i + 1
      used_ext_refs[base_ext_ref] = count
      count == 1 ? base_ext_ref : "#{base_ext_ref}:#{count}"
    end

    def persist_plans!(desired_plans, existing_plans)
      persisted = []
      remaining_existing = existing_plans.dup

      CreditCardInstallment.transaction do
        desired_plans.each do |plan_attrs|
          entry_ids = plan_attrs[:cluster_entry_ids]
          match = remaining_existing.find { |p| p.external_reference == plan_attrs[:external_reference] } ||
                  remaining_existing.find { |p| p.source_entry_id.present? && entry_ids.include?(p.source_entry_id) }

          inferred_category_id = plan_attrs[:source_entry]&.transaction&.category_id

          attrs = {
            name: plan_attrs[:name],
            installment_amount: plan_attrs[:installment_amount],
            currency: @account.currency,
            total_installments: plan_attrs[:total_installments],
            current_installment: plan_attrs[:current_installment],
            first_bill_date: plan_attrs[:first_bill_date],
            status: plan_attrs[:status],
            external_reference: plan_attrs[:external_reference],
            source_entry: plan_attrs[:source_entry]
          }

          if match
            remaining_existing.delete(match)
            attrs[:category_id] = inferred_category_id if match.category_id.blank? && inferred_category_id.present?
            match.update!(attrs)
            persisted << match
          else
            attrs[:category_id] = inferred_category_id if inferred_category_id.present?
            persisted << @account.credit_card_installments.create!(attrs)
          end
        end

        remaining_existing.each(&:destroy!)
      end

      persisted
    end
end
