# frozen_string_literal: true

# Models a credit card installment plan (e.g., 4/15 of R$ 58,15) to project
# future statement commitments without creating synthetic future-dated entries
# that would distort current balances or duplicate Pluggy-synced charges.
class CreditCardInstallment < ApplicationRecord
  include Monetizable

  STATUSES = %w[active completed cancelled].freeze
  # Matches both spaced ("1/12") and glued Brazilian bank suffixes ("NaturaS05/05", "ACES02/02").
  INSTALLMENT_PATTERN = /(\d{1,2})\s*\/\s*(\d{1,2})\b/

  belongs_to :account
  belongs_to :category, optional: true
  belongs_to :source_entry, class_name: "Entry", optional: true

  monetize :installment_amount

  enum :status, STATUSES.index_by(&:itself), validate: true, default: "active"

  validates :name, presence: true, length: { maximum: 255 }
  validates :installment_amount, presence: true, numericality: { greater_than: 0 }
  validates :currency, presence: true
  validates :total_installments, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 2, less_than_or_equal_to: 120 }
  validates :current_installment, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
  validates :first_bill_date, presence: true
  validate :account_must_be_credit_card
  validate :current_installment_within_total
  validate :category_belongs_to_family

  scope :ordered, -> { order(first_bill_date: :asc, created_at: :desc) }

  after_commit :sync_manual_ledger!, on: %i[create update]
  before_destroy :destroy_manual_ledger_entries!
  after_destroy_commit :sync_account_after_manual_ledger_destroy

  def manual_ledger_eligible?
    CreditCardInstallment::ManualLedgerSync.new(self).eligible?
  end

  def sync_manual_ledger!(as_of: Date.current)
    CreditCardInstallment::ManualLedgerSync.new(self, as_of: as_of).sync!
  end

  def self.sync_manual_ledgers!(account, as_of: Date.current)
    return 0 unless account&.credit_card? && account.manual?

    synced = 0
    account.credit_card_installments.ordered.each do |plan|
      synced += 1 if plan.sync_manual_ledger!(as_of: as_of)
    end
    synced
  end

  # Number of installments still remaining from `current_installment` through `total_installments`.
  def remaining_installments
    return 0 unless active?

    [ total_installments - current_installment + 1, 0 ].max
  end

  def remaining_amount
    return BigDecimal(0) unless active?

    installment_amount * remaining_installments
  end

  def remaining_amount_money
    Money.new(remaining_amount, currency)
  end

  def total_plan_amount
    installment_amount * total_installments
  end

  def total_plan_amount_money
    Money.new(total_plan_amount, currency)
  end

  # Dates (by month) of all remaining installments starting at `first_bill_date`.
  def remaining_bill_dates
    return [] unless active?

    (0...remaining_installments).map { |offset| first_bill_date.advance(months: offset) }
  end

  def last_bill_date
    return first_bill_date unless active? && remaining_installments.positive?

    first_bill_date.advance(months: remaining_installments - 1)
  end

  def advance!
    if current_installment >= total_installments
      update!(status: "completed")
    else
      update!(
        current_installment: current_installment + 1,
        first_bill_date: first_bill_date.advance(months: 1)
      )
    end
  end

  # Groups active installment commitments by statement month for the next `months` months.
  def self.future_statement_totals(account, months: 12, as_of: Date.current)
    start_month = as_of.beginning_of_month
    month_buckets = (0...months).each_with_object({}) do |offset, hash|
      month_date = start_month.advance(months: offset)
      hash[month_date] = { total: BigDecimal(0), count: 0, items: [] }
    end

    account.credit_card_installments.active.ordered.each do |plan|
      plan.remaining_bill_dates.each_with_index do |bill_date, idx|
        bucket_key = bill_date.beginning_of_month
        next unless month_buckets.key?(bucket_key)

        month_buckets[bucket_key][:total] += plan.installment_amount
        month_buckets[bucket_key][:count] += 1
        month_buckets[bucket_key][:items] << {
          plan: plan,
          installment_number: plan.current_installment + idx,
          bill_date: bill_date
        }
      end
    end

    month_buckets
  end

  # Parses installment info from Pluggy metadata or Brazilian description patterns (e.g. "4/15").
  def self.extract_installment_info(name:, pluggy_metadata: nil)
    meta = (pluggy_metadata || {}).with_indifferent_access
    total = meta[:totalInstallments]&.to_i
    current = meta[:installmentNumber]&.to_i

    if total.present? && total >= 2 && total <= 120
      current = current.present? && current.between?(1, total) ? current : 1
      return { current: current, total: total, bill_post_date: parse_bill_date(meta[:billPostDate]) }
    end

    match = name.to_s.match(INSTALLMENT_PATTERN)
    return nil unless match

    parsed_current = match[1].to_i
    parsed_total = match[2].to_i
    return nil unless parsed_total.between?(2, 48) && parsed_current.between?(1, parsed_total)

    { current: parsed_current, total: parsed_total, bill_post_date: parse_bill_date(meta[:billPostDate]) }
  end

  def self.reconcile_pluggy!(account, as_of: Date.current)
    PluggyReconciler.new(account, as_of: as_of).reconcile!
  end

  # Creates or advances an installment plan when Pluggy syncs a parcelled credit card charge.
  def self.upsert_from_pluggy!(account:, entry:, name:, amount:, date:, pluggy_metadata: nil)
    return nil unless account&.credit_card? && amount.to_d.positive?

    info = extract_installment_info(name: name, pluggy_metadata: pluggy_metadata)
    return nil unless info

    bill_date = info[:bill_post_date] || date.to_date
    clean_label = name.to_s.gsub(INSTALLMENT_PATTERN, "").squish.presence || name.to_s.strip
    # Round to whole currency unit so 1-cent first-installment rounding (e.g. 522.02 vs 522.01) still links to the same plan.
    ext_ref = "pluggy:#{clean_label.downcase}:#{info[:total]}:#{amount.to_d.round(0).to_i}"

    plan = account.credit_card_installments.find_by(external_reference: ext_ref)
    if plan
      if info[:current] > plan.current_installment || (info[:current] == plan.current_installment && bill_date > plan.first_bill_date)
        remaining = [ plan.total_installments - info[:current] + 1, 0 ].max
        computed_last = remaining.positive? ? bill_date.advance(months: remaining - 1) : bill_date
        new_status = (info[:current] >= plan.total_installments || computed_last < Date.current.beginning_of_month) ? "completed" : "active"
        plan.update!(
          current_installment: info[:current],
          first_bill_date: bill_date,
          installment_amount: amount.to_d,
          source_entry: entry,
          status: new_status
        )
      end
      return plan
    end

    remaining = [ info[:total] - info[:current] + 1, 0 ].max
    computed_last = remaining.positive? ? bill_date.advance(months: remaining - 1) : bill_date
    initial_status = (info[:current] >= info[:total] || computed_last < Date.current.beginning_of_month) ? "completed" : "active"

    account.credit_card_installments.create!(
      name: clean_label[0..254],
      installment_amount: amount.to_d,
      currency: account.currency,
      total_installments: info[:total],
      current_installment: info[:current],
      first_bill_date: bill_date,
      status: initial_status,
      external_reference: ext_ref,
      source_entry: entry
    )
  end

  def self.parse_bill_date(value)
    return nil if value.blank?

    Date.parse(value.to_s)
  rescue ArgumentError
    nil
  end
  private_class_method :parse_bill_date

  private
    def account_must_be_credit_card
      return if account.blank? || account.credit_card?

      errors.add(:account, :must_be_credit_card)
    end

    def current_installment_within_total
      return if current_installment.blank? || total_installments.blank?
      return if current_installment <= total_installments

      errors.add(:current_installment, :cannot_exceed_total)
    end

    def category_belongs_to_family
      return if category.blank? || account.blank?
      return if category.family_id == account.family_id

      errors.add(:category, :invalid)
    end

    def destroy_manual_ledger_entries!
      sync = CreditCardInstallment::ManualLedgerSync.new(self)
      if sync.destroy_entries!
        @destroyed_manual_ledger_window = [ Date.current, sync.destroyed_earliest_date ].compact.min
      end
    end

    def sync_account_after_manual_ledger_destroy
      return unless @destroyed_manual_ledger_window

      window_start = @destroyed_manual_ledger_window
      @destroyed_manual_ledger_window = nil
      account&.sync_later(window_start_date: window_start)
    end
end
