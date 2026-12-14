# frozen_string_literal: true

# View-model PORO powering the Brazilian Credit Cards Panel (`/cards`).
# Isolates Brazilian monthly statement, installment, and payment-reconciliation
# views from upstream Sure's US `CreditCard#statement_summary`.
class CreditCardsPanel::Summary
  PROJECTION_MONTHS = 5
  SERIES_TONES = %i[indigo violet amber green fuchsia].freeze

  BillItem = Data.define(:date, :name, :installment_label, :category_name, :amount)
  BillView = Data.define(
    :key, :label, :close_date, :due_date, :status, :total, :paid_amount,
    :paid_via, :matched_transfer, :items, :installment_total, :installment_count,
    :spot_total, :spot_count, :source_label
  )
  CardView = Data.define(
    :account, :id, :name, :last4, :brand, :source, :tone, :close_day, :due_day,
    :limit_total, :limit_used, :limit_available, :limit_pct,
    :bills, :current_bill, :last_paid_bill, :writable
  )
  ProjectionSegment = Data.define(:card, :amount, :pct_of_max)
  ProjectionMonth = Data.define(:key, :label, :total, :segments)
  ReconciliationRow = Data.define(
    :card, :bill, :transfer, :status, :source_account_name,
    :source_description, :source_date, :installments_settled
  )

  attr_reader :all_cards, :cards, :selected_card, :selected_bill,
              :next_due_total, :open_count, :closed_count,
              :total_committed, :total_limit, :total_available, :global_limit_pct,
              :paid_this_month_total, :paid_this_month_count,
              :monthly_projection, :active_installments,
              :installments_remaining_total, :installments_monthly_total,
              :relief_60d_amount, :ending_soon_count, :reconciliations,
              :currency, :as_of

  def initialize(family:, user:, account_id: nil, selected_card_id: nil, selected_bill_key: nil, as_of: Date.current)
    @family = family
    @user = user
    @account_id = account_id.presence
    @selected_card_id = selected_card_id.presence
    @selected_bill_key = selected_bill_key.presence
    @as_of = as_of.to_date
    @currency = family&.currency || "BRL"

    build!
  end

  private
    def build!
      accounts = @user.accessible_accounts.visible
        .where(accountable_type: "CreditCard")
        .includes(:accountable, :credit_card_bills, :credit_card_installments, account_providers: :provider)
        .order(:name)
        .to_a

      @all_cards = accounts.each_with_index.map do |account, idx|
        build_card_view(account, SERIES_TONES[idx % SERIES_TONES.length])
      end

      @cards = @account_id ? @all_cards.select { |c| c.id == @account_id } : @all_cards
      @cards = @all_cards if @cards.empty? && @account_id.present?

      @selected_card = @all_cards.find { |c| c.id == (@selected_card_id || @account_id) } || @cards.first || @all_cards.first
      @selected_bill = if @selected_card
        @selected_card.bills.find { |b| b.key == @selected_bill_key } ||
          @selected_card.current_bill ||
          @selected_card.bills.first
      end

      compute_kpis!
      compute_projection!
      compute_installments!
      compute_reconciliations!
    end

    def build_card_view(account, tone)
      card = account.credit_card
      pluggy_account = account.account_providers.find { |ap| ap.provider_type == "PluggyAccount" }&.provider
      raw_payload = (pluggy_account&.raw_payload || {}).with_indifferent_access
      credit_data = (raw_payload[:creditData] || {}).with_indifferent_access

      entries = account.entries
        .where(entryable_type: "Transaction")
        .where("entries.date >= ?", @as_of - 4.months)
        .includes(entryable: :category)
        .order(date: :asc, id: :asc)
        .to_a

      transfers = Transfer
        .joins(inflow_transaction: :entry)
        .where(entries: { account_id: account.id })
        .includes(outflow_transaction: { entry: :account }, inflow_transaction: :entry)
        .to_a

      persisted_bills = account.credit_card_bills.ordered.where("due_date >= ?", @as_of - 3.months).to_a

      bills = if persisted_bills.any?
        build_bills_from_persisted(account, persisted_bills, entries, transfers)
      else
        build_virtual_bills(account, card, entries, transfers)
      end

      current_bill = bills.find { |b| b.status == "closed" } ||
                     bills.find { |b| b.status == "open" } ||
                     bills.find { |b| b.status == "future" } ||
                     bills.last
      last_paid_bill = bills.select { |b| b.status == "paid" }.max_by(&:due_date)

      limit_used = account.balance.to_d
      limit_available = card&.available_credit&.to_d || parse_decimal(credit_data[:availableCreditLimit])
      pluggy_limit = parse_decimal(credit_data[:creditLimit])
      limit_total = pluggy_limit || (limit_available ? limit_used + limit_available : nil)
      limit_pct = limit_total&.positive? ? ((limit_used / limit_total) * 100).round.clamp(0, 100) : nil

      last4 = pluggy_account&.account_number.to_s.last(4).presence
      brand = credit_data[:brand].presence || (pluggy_account ? "Cartão" : "Manual")
      close_day = card&.statement_close_day || persisted_bills.last&.closing_date&.day
      due_day = card&.due_day || persisted_bills.last&.due_date&.day

      CardView.new(
        account: account,
        id: account.id,
        name: account.name,
        last4: last4,
        brand: brand,
        source: pluggy_account ? :pluggy : :manual,
        tone: tone,
        close_day: close_day,
        due_day: due_day,
        limit_total: limit_total,
        limit_used: limit_used,
        limit_available: limit_available,
        limit_pct: limit_pct,
        bills: bills,
        current_bill: current_bill,
        last_paid_bill: last_paid_bill,
        writable: account.writable_by?(@user)
      )
    end

    def build_bills_from_persisted(account, persisted_bills, entries, transfers)
      charge_entries = entries.select { |e| e.amount.to_d.positive? }
      payment_entries = entries.select { |e| e.amount.to_d.negative? }
      views = []

      persisted_bills.each_with_index do |bill, idx|
        prev_close = idx.positive? ? persisted_bills[idx - 1].closing_date : nil
        matched_items = charge_entries.select do |entry|
          bill_id = entry.transaction&.extra&.dig("pluggy", "bill_id")
          if bill_id.present?
            bill_id == bill.external_id
          elsif bill.closing_date.present?
            start_d = prev_close ? prev_close + 1.day : bill.closing_date.prev_month + 1.day
            effective_d = effective_entry_date(entry)
            effective_d >= start_d && effective_d <= bill.closing_date
          else
            effective_entry_date(entry).strftime("%Y-%m") == bill.month_key
          end
        end

        transfer = find_matching_transfer(transfers, bill.due_date, bill.total_amount.to_d)
        payment_entry = find_matching_payment_entry(payment_entries, bill.due_date, bill.total_amount.to_d)
        paid_via = describe_payment(transfer, payment_entry)

        views << build_bill_view(
          key: bill.month_key,
          label: I18n.l(bill.due_date, format: "%b/%Y"),
          close_date: bill.closing_date,
          due_date: bill.due_date,
          status: bill.status,
          total: bill.total_amount.to_d,
          paid_amount: bill.paid_amount.to_d,
          paid_via: paid_via,
          matched_transfer: transfer,
          entries: matched_items,
          currency: account.currency,
          source_label: bill.source == "manual" ? "Manual / PDF" : "Pluggy Bills API"
        )
      end

      last_due = persisted_bills.last.due_date
      append_projected_future_bills!(
        views: views,
        account: account,
        charge_entries: charge_entries,
        after_date: last_due,
        due_day: last_due.day,
        close_day: persisted_bills.last.closing_date&.day
      )

      views.sort_by(&:due_date)
    end

    def build_virtual_bills(account, card, entries, transfers)
      due_day = card&.due_day || 10
      close_day = card&.statement_close_day
      charge_entries = entries.select { |e| e.amount.to_d.positive? }
      payment_entries = entries.select { |e| e.amount.to_d.negative? }

      # Group charge entries by due-month cycle
      grouped = Hash.new { |h, k| h[k] = [] }
      charge_entries.each do |entry|
        due_d = infer_due_date(entry, close_day: close_day, due_day: due_day)
        grouped[due_d.strftime("%Y-%m")] << entry
      end

      # Ensure current month and recent payment months exist
      current_due = day_in_month(@as_of, due_day)
      current_due = current_due.next_month if close_day && @as_of.day > close_day && due_day <= close_day
      grouped[current_due.strftime("%Y-%m")] ||= []

      views = grouped.keys.sort.map do |month_key|
        year, month = month_key.split("-").map(&:to_i)
        due_d = day_in_month(Date.new(year, month, 1), due_day)
        close_d = close_day ? infer_close_date_for_due(due_d, close_day: close_day, due_day: due_day) : nil
        month_entries = grouped[month_key]

        transfer = find_matching_transfer(transfers, due_d, month_entries.sum { |e| e.amount.to_d })
        payment_entry = find_matching_payment_entry(payment_entries, due_d, month_entries.sum { |e| e.amount.to_d })

        total = month_entries.sum { |e| e.amount.to_d }
        paid_amount = payment_entry ? payment_entry.amount.to_d.abs : BigDecimal(0)
        total = paid_amount if total.zero? && paid_amount.positive?

        status = if paid_amount.positive? && (total.zero? || paid_amount >= total - BigDecimal("0.05"))
          "paid"
        elsif due_d < @as_of || (close_d.present? && close_d < @as_of)
          "closed"
        elsif due_d <= @as_of.advance(days: 45)
          "open"
        else
          "future"
        end

        build_bill_view(
          key: month_key,
          label: I18n.l(due_d, format: "%b/%Y"),
          close_date: close_d,
          due_date: due_d,
          status: status,
          total: total,
          paid_amount: paid_amount,
          paid_via: describe_payment(transfer, payment_entry),
          matched_transfer: transfer,
          entries: month_entries,
          currency: account.currency,
          source_label: account.account_providers.any? ? "Ciclo Pluggy" : "Manual / PDF"
        )
      end

      last_due = views.map(&:due_date).max || current_due
      append_projected_future_bills!(
        views: views,
        account: account,
        charge_entries: charge_entries,
        after_date: last_due,
        due_day: due_day,
        close_day: close_day
      )

      views.select { |v| v.due_date >= @as_of - 3.months }.sort_by(&:due_date)
    end

    def append_projected_future_bills!(views:, account:, charge_entries:, after_date:, due_day:, close_day:)
      existing_keys = views.map(&:key).to_set

      # 1) Future Pluggy entries beyond existing bills
      future_entries = charge_entries.select { |e| effective_entry_date(e) > after_date }
      future_by_month = future_entries.group_by { |e| effective_entry_date(e).strftime("%Y-%m") }

      future_by_month.each do |month_key, month_entries|
        next if existing_keys.include?(month_key)

        year, month = month_key.split("-").map(&:to_i)
        due_d = day_in_month(Date.new(year, month, 1), due_day)
        close_d = close_day ? infer_close_date_for_due(due_d, close_day: close_day, due_day: due_day) : nil
        total = month_entries.sum { |e| e.amount.to_d }

        status = due_d <= @as_of.advance(days: 45) ? "open" : "future"

        views << build_bill_view(
          key: month_key,
          label: I18n.l(due_d, format: "%b/%Y"),
          close_date: close_d,
          due_date: due_d,
          status: status,
          total: total,
          paid_amount: BigDecimal(0),
          paid_via: nil,
          matched_transfer: nil,
          entries: month_entries,
          currency: account.currency,
          source_label: "Parcelas futuras"
        )
        existing_keys << month_key
      end

      # 2) Active manual/projected installments for months not already covered
      projected_items = Hash.new { |h, k| h[k] = [] }
      account.credit_card_installments.active.ordered.each do |plan|
        plan.remaining_bill_dates.each_with_index do |bill_date, idx|
          month_key = bill_date.strftime("%Y-%m")
          next if existing_keys.include?(month_key)

          projected_items[month_key] << BillItem.new(
            date: bill_date,
            name: plan.name,
            installment_label: "#{plan.current_installment + idx}/#{plan.total_installments}",
            category_name: plan.category&.name,
            amount: plan.installment_amount.to_d
          )
        end
      end

      projected_items.each do |month_key, items|
        year, month = month_key.split("-").map(&:to_i)
        due_d = day_in_month(Date.new(year, month, 1), due_day)
        close_d = close_day ? infer_close_date_for_due(due_d, close_day: close_day, due_day: due_day) : nil
        total = items.sum(&:amount)

        views << BillView.new(
          key: month_key,
          label: I18n.l(due_d, format: "%b/%Y"),
          close_date: close_d,
          due_date: due_d,
          status: "future",
          total: total,
          paid_amount: BigDecimal(0),
          paid_via: nil,
          matched_transfer: nil,
          items: items,
          installment_total: total,
          installment_count: items.size,
          spot_total: BigDecimal(0),
          spot_count: 0,
          source_label: "Projeção de parcelamentos"
        )
      end
    end

    def build_bill_view(key:, label:, close_date:, due_date:, status:, total:, paid_amount:, paid_via:, matched_transfer:, entries:, currency:, source_label:)
      items = entries.map do |entry|
        pluggy_meta = entry.transaction&.extra&.dig("pluggy") || {}
        inst_num = pluggy_meta["installment_number"]
        inst_tot = pluggy_meta["total_installments"]
        inst_label = if inst_num.present? && inst_tot.present?
          "#{inst_num}/#{inst_tot}"
        elsif (m = entry.name.to_s.match(CreditCardInstallment::INSTALLMENT_PATTERN))
          "#{m[1].to_i}/#{m[2].to_i}"
        end

        BillItem.new(
          date: entry.date,
          name: entry.name,
          installment_label: inst_label,
          category_name: entry.transaction&.category&.name,
          amount: entry.amount.to_d
        )
      end

      inst_items = items.select(&:installment_label)
      spot_items = items.reject(&:installment_label)

      BillView.new(
        key: key,
        label: label,
        close_date: close_date,
        due_date: due_date,
        status: status,
        total: total,
        paid_amount: paid_amount,
        paid_via: paid_via,
        matched_transfer: matched_transfer,
        items: items,
        installment_total: inst_items.sum(&:amount),
        installment_count: inst_items.size,
        spot_total: spot_items.sum(&:amount),
        spot_count: spot_items.size,
        source_label: source_label
      )
    end

    def compute_kpis!
      @next_due_total = @cards.sum { |c| c.current_bill && c.current_bill.status != "paid" ? c.current_bill.total : BigDecimal(0) }
      @open_count = @cards.count { |c| c.current_bill&.status == "open" }
      @closed_count = @cards.count { |c| c.current_bill&.status == "closed" }
      @total_committed = @cards.sum(&:limit_used)

      cards_with_limit = @cards.select { |c| c.limit_total.present? }
      @total_limit = cards_with_limit.sum(&:limit_total)
      @total_available = @cards.sum { |c| c.limit_available || BigDecimal(0) }
      @global_limit_pct = @total_limit.positive? ? ((@total_committed / @total_limit) * 100).round.clamp(0, 100) : nil

      current_month_key = @as_of.strftime("%Y-%m")
      paid_bills = @cards.flat_map(&:bills).select { |b| b.status == "paid" && b.key == current_month_key }
      @paid_this_month_total = paid_bills.sum(&:paid_amount)
      @paid_this_month_count = paid_bills.size
    end

    def compute_projection!
      start_month = @as_of.beginning_of_month
      months = (0...PROJECTION_MONTHS).map { |offset| start_month.advance(months: offset) }

      raw = months.map do |month_date|
        key = month_date.strftime("%Y-%m")
        by_card = @cards.filter_map do |card|
          bill = card.bills.find { |b| b.key == key && b.status != "paid" }
          next unless bill && bill.total.positive?

          { card: card, amount: bill.total }
        end

        {
          key: key,
          label: I18n.l(month_date, format: "%b/%Y"),
          total: by_card.sum { |seg| seg[:amount] },
          by_card: by_card
        }
      end

      max_total = [ raw.map { |m| m[:total] }.max || BigDecimal(0), BigDecimal(1) ].max
      @monthly_projection = raw.map do |m|
        segments = m[:by_card].map do |seg|
          ProjectionSegment.new(
            card: seg[:card],
            amount: seg[:amount],
            pct_of_max: ((seg[:amount] / max_total) * 100).round(1)
          )
        end
        ProjectionMonth.new(key: m[:key], label: m[:label], total: m[:total], segments: segments)
      end
    end

    def compute_installments!
      card_by_account_id = @cards.index_by(&:id)
      @active_installments = @cards.flat_map { |c| c.account.credit_card_installments.active.includes(:category).to_a }
        .sort_by { |plan| [ plan.first_bill_date, plan.name ] }
        .map { |plan| [ plan, card_by_account_id[plan.account_id] ] }

      @installments_remaining_total = @active_installments.sum { |plan, _| plan.remaining_amount }
      @installments_monthly_total = @active_installments.sum { |plan, _| plan.installment_amount }
      ending_soon = @active_installments.select { |plan, _| plan.remaining_installments <= 2 }
      @relief_60d_amount = ending_soon.sum { |plan, _| plan.installment_amount }
      @ending_soon_count = ending_soon.size
    end

    def compute_reconciliations!
      rows = []
      @cards.each do |card|
        card.bills.select { |b| %w[paid closed].include?(b.status) }.sort_by(&:due_date).reverse.first(2).each do |bill|
          transfer = bill.matched_transfer
          outflow_entry = transfer&.outflow_transaction&.entry
          settled_count = bill.status == "paid" ? bill.installment_count : 0

          rows << ReconciliationRow.new(
            card: card,
            bill: bill,
            transfer: transfer,
            status: bill.status,
            source_account_name: outflow_entry&.account&.name,
            source_description: outflow_entry&.name,
            source_date: outflow_entry&.date,
            installments_settled: settled_count
          )
        end
      end

      @reconciliations = rows.sort_by { |r| r.bill.due_date }.reverse
    end

    def effective_entry_date(entry)
      bpd = entry.transaction&.extra&.dig("pluggy", "bill_post_date")
      parsed_bpd = bpd.present? ? (Date.parse(bpd.to_s) rescue nil) : nil
      [ entry.date.to_date, parsed_bpd ].compact.max
    end

    def infer_due_date(entry, close_day:, due_day:)
      eff = effective_entry_date(entry)
      return day_in_month(eff, due_day) if eff > @as_of

      if close_day
        base = eff.day > close_day ? eff.next_month : eff
        due = day_in_month(base, due_day)
        due = due.next_month if due_day < close_day
        due
      else
        day_in_month(eff, due_day)
      end
    end

    def infer_close_date_for_due(due_date, close_day:, due_day:)
      base = due_day < close_day ? due_date.prev_month : due_date
      day_in_month(base, close_day)
    end

    def day_in_month(date, day)
      Date.new(date.year, date.month, [ day, Time.days_in_month(date.month, date.year) ].min)
    end

    def find_matching_transfer(transfers, due_date, total_amount)
      window = (due_date - 15.days)..(due_date + 10.days)
      candidates = transfers.select { |t| t.inflow_transaction&.entry && window.cover?(t.inflow_transaction.entry.date) }
      candidates.min_by { |t| (t.inflow_transaction.entry.amount.to_d.abs - total_amount).abs }
    end

    def find_matching_payment_entry(payment_entries, due_date, total_amount)
      window = (due_date - 15.days)..(due_date + 10.days)
      candidates = payment_entries.select do |entry|
        window.cover?(entry.date) && entry.name.to_s.match?(CreditCardBill::PAYMENT_NAME_PATTERN)
      end
      candidates.min_by { |e| (e.amount.to_d.abs - total_amount).abs }
    end

    def describe_payment(transfer, payment_entry)
      if transfer&.outflow_transaction&.entry
        outflow = transfer.outflow_transaction.entry
        "#{outflow.account.name} · #{outflow.name}"
      elsif payment_entry
        payment_entry.name
      end
    end

    def parse_decimal(value)
      return nil if value.blank?

      BigDecimal(value.to_s)
    rescue ArgumentError
      nil
    end
end
