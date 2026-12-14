# frozen_string_literal: true

# Synchronizes remaining installments of manual (unlinked) credit card plans into
# Transaction entries so each installment appears in the card's Activity feed and
# contributes to current debt without affecting Pluggy-synced cards.
class CreditCardInstallment::ManualLedgerSync
  INSTALLMENT_SOURCE = "manual_installment"
  EXTRA_KEY = "credit_card_installment"

  def initialize(installment, as_of: Date.current)
    @installment = installment
    @account = installment.account
    @as_of = as_of.to_date
  end

  def eligible?
    return false unless @account&.credit_card? && @account.manual?

    !@installment.external_reference.to_s.start_with?("pluggy:")
  end

  def sync!
    return false unless eligible?

    changed = false
    affected_dates = []

    ActiveRecord::Base.transaction do
      existing = generated_entries_by_number

      if @installment.active?
        desired = desired_installments

        existing.each do |number, entry|
          next if desired.key?(number)
          next unless entry.date > @as_of

          affected_dates << entry.date
          entry.destroy!
          changed = true
        end

        desired.each do |number, attrs|
          if (entry = existing[number])
            old_date = entry.date
            if update_entry!(entry, attrs, number)
              affected_dates << old_date << attrs[:date]
              changed = true
            end
          else
            create_entry!(attrs, number)
            affected_dates << attrs[:date]
            changed = true
          end
        end
      else
        existing.each_value do |entry|
          next unless entry.date > @as_of

          affected_dates << entry.date
          entry.destroy!
          changed = true
        end
      end
    end

    schedule_sync_jobs(affected_dates) if changed
    changed
  end

  def destroy_entries!
    return false unless eligible?

    entries = generated_entries
    return false if entries.empty?

    affected_dates = entries.map(&:date)

    ActiveRecord::Base.transaction do
      entries.each(&:destroy!)
    end

    @destroyed_earliest_date = affected_dates.compact.min
    true
  end

  attr_reader :destroyed_earliest_date

  def entry_date_for_bill_date(bill_date)
    card = @account.credit_card
    close_day = card&.statement_close_day
    return bill_date unless close_day.present?

    due_day = card.due_day || bill_date.day
    base = due_day < close_day ? bill_date.prev_month : bill_date
    day = [ close_day, Time.days_in_month(base.month, base.year) ].min
    Date.new(base.year, base.month, day)
  end

  private
    def desired_installments
      skip_number = source_entry_installment_number
      total = @installment.total_installments

      (@installment.current_installment..total).each_with_object({}) do |number, hash|
        next if number == skip_number

        offset = number - @installment.current_installment
        bill_date = @installment.first_bill_date.advance(months: offset)

        hash[number] = {
          name: "#{@installment.name} (#{number}/#{total})"[0..254],
          amount: @installment.installment_amount,
          currency: @installment.currency,
          date: entry_date_for_bill_date(bill_date),
          notes: @installment.notes,
          category_id: @installment.category_id
        }
      end
    end

    def source_entry_installment_number
      return nil unless @installment.source_entry.present?

      info = CreditCardInstallment.extract_installment_info(name: @installment.source_entry.name)
      info&.dig(:current)
    end

    def generated_entries
      @account.entries
        .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id AND entries.entryable_type = 'Transaction'")
        .where(source: INSTALLMENT_SOURCE)
        .where("transactions.extra -> ? ->> 'id' = ?", EXTRA_KEY, @installment.id.to_s)
        .includes(:entryable)
        .to_a
    end

    def generated_entries_by_number
      generated_entries.each_with_object({}) do |entry, hash|
        number = entry.transaction&.extra&.dig(EXTRA_KEY, "installment_number")&.to_i
        hash[number] = entry if number.present?
      end
    end

    def create_entry!(attrs, number)
      entry = @account.entries.create!(
        name: attrs[:name],
        amount: attrs[:amount],
        currency: attrs[:currency],
        date: attrs[:date],
        notes: attrs[:notes],
        source: INSTALLMENT_SOURCE,
        entryable: Transaction.new(
          category_id: attrs[:category_id],
          extra: {
            EXTRA_KEY => {
              "id" => @installment.id,
              "installment_number" => number
            }
          }
        )
      )

      EntryScheduledSyncJob.schedule_for(entry)
      entry
    end

    def update_entry!(entry, attrs, number)
      txn = entry.transaction
      desired_extra = (txn.extra || {}).merge(
        EXTRA_KEY => { "id" => @installment.id, "installment_number" => number }
      )

      entry_changed = entry.name != attrs[:name] ||
                      entry.amount != attrs[:amount] ||
                      entry.currency != attrs[:currency] ||
                      entry.date != attrs[:date] ||
                      entry.notes != attrs[:notes]
      txn_changed = txn.category_id != attrs[:category_id] || txn.extra != desired_extra

      return false unless entry_changed || txn_changed

      entry.update!(
        name: attrs[:name],
        amount: attrs[:amount],
        currency: attrs[:currency],
        date: attrs[:date],
        notes: attrs[:notes]
      ) if entry_changed

      txn.update!(
        category_id: attrs[:category_id],
        extra: desired_extra
      ) if txn_changed

      EntryScheduledSyncJob.schedule_for(entry) if entry_changed
      true
    end

    def schedule_sync_jobs(affected_dates = [])
      earliest = ([ @as_of ] + affected_dates.compact).min
      @account.sync_later(window_start_date: earliest)
    end
end
