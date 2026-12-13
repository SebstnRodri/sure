# frozen_string_literal: true

# Represents a Brazilian credit card monthly statement (fatura), sourced either
# from Pluggy's `/bills` API or manually tracked/imported.
class CreditCardBill < ApplicationRecord
  include Monetizable

  STATUSES = %w[paid closed open future].freeze
  PAYMENT_NAME_PATTERN = /\b(pagamento|pagto|payment|fatura)\b/i

  belongs_to :account

  monetize :total_amount, :paid_amount

  enum :status, STATUSES.index_by(&:itself), validate: true, default: "open"

  validates :due_date, presence: true
  validates :currency, presence: true
  validates :total_amount, presence: true, numericality: true
  validate :account_must_be_credit_card

  scope :ordered, -> { order(due_date: :asc) }

  def month_key
    due_date.strftime("%Y-%m")
  end

  def remaining_amount
    [ total_amount.to_d - paid_amount.to_d, BigDecimal(0) ].max
  end

  def remaining_amount_money
    Money.new(remaining_amount, currency)
  end

  def self.sync_from_pluggy!(account, bills_payload, as_of: Date.current)
    return [] unless account&.credit_card? && bills_payload.present?

    payments = payment_entries_for(account, as_of: as_of)
    synced = []

    Array(bills_payload).each do |raw|
      data = raw.with_indifferent_access
      next if data[:id].blank? || data[:dueDate].blank?

      due_date = parse_date(data[:dueDate])
      next unless due_date

      closing_date = parse_date(data[:billClosingDate])
      total_amount = parse_decimal(data[:totalAmount]) || BigDecimal(0)
      minimum_payment_amount = parse_decimal(data[:minimumPaymentAmount])
      paid_from_payload = Array(data[:payments]).sum do |p|
        (parse_decimal(p["amount"] || p[:amount]) || BigDecimal(0)).abs
      end

      effective_paid = compute_effective_paid(
        paid_from_payload: paid_from_payload,
        payments: payments,
        due_date: due_date,
        total_amount: total_amount
      )

      bill = account.credit_card_bills.find_or_initialize_by(external_id: data[:id].to_s)
      bill.assign_attributes(
        source: "pluggy",
        due_date: due_date,
        closing_date: closing_date,
        total_amount: total_amount,
        minimum_payment_amount: minimum_payment_amount,
        paid_amount: effective_paid,
        currency: data[:totalAmountCurrencyCode].presence || account.currency,
        status: compute_status(total_amount: total_amount, effective_paid: effective_paid, due_date: due_date, closing_date: closing_date, as_of: as_of),
        raw_payload: data.to_h
      )
      bill.save!
      synced << bill
    end

    synced
  end

  def self.refresh_payment_statuses!(account, as_of: Date.current)
    return [] unless account&.credit_card?

    bills = account.credit_card_bills.ordered.to_a
    return [] if bills.empty?

    payments = payment_entries_for(account, as_of: as_of)

    bills.each do |bill|
      paid_from_payload = Array(bill.raw_payload&.[]("payments")).sum do |p|
        (parse_decimal(p["amount"] || p[:amount]) || BigDecimal(0)).abs
      end
      effective_paid = compute_effective_paid(
        paid_from_payload: paid_from_payload,
        payments: payments,
        due_date: bill.due_date,
        total_amount: bill.total_amount.to_d
      )
      new_status = compute_status(
        total_amount: bill.total_amount.to_d,
        effective_paid: effective_paid,
        due_date: bill.due_date,
        closing_date: bill.closing_date,
        as_of: as_of
      )
      bill.update!(paid_amount: effective_paid, status: new_status) if bill.paid_amount.to_d != effective_paid || bill.status != new_status
    end

    bills
  end

  def self.payment_entries_for(account, as_of:)
    base = account.entries
      .where(entryable_type: "Transaction")
      .where("entries.amount < 0 AND entries.date <= ?", as_of)

    transfer_ids = base
      .joins("INNER JOIN transfers ON transfers.inflow_transaction_id = entries.entryable_id")
      .pluck(:id)

    base.select(:id, :date, :name, :amount).select do |entry|
      transfer_ids.include?(entry.id) || entry.name.to_s.match?(PAYMENT_NAME_PATTERN)
    end
  end
  private_class_method :payment_entries_for

  def self.compute_effective_paid(paid_from_payload:, payments:, due_date:, total_amount:)
    window = (due_date - 15.days)..(due_date + 10.days)
    candidates = payments.select { |entry| window.cover?(entry.date) }
    matched = candidates.min_by { |entry| (entry.amount.to_d.abs - total_amount).abs }
    paid_from_entries = matched ? matched.amount.to_d.abs : BigDecimal(0)

    [ paid_from_payload, paid_from_entries ].max
  end
  private_class_method :compute_effective_paid

  def self.compute_status(total_amount:, effective_paid:, due_date:, closing_date:, as_of:)
    return "paid" if total_amount <= 0 && due_date <= as_of
    return "paid" if total_amount.positive? && effective_paid >= total_amount - BigDecimal("0.05")
    return "closed" if due_date < as_of || (closing_date.present? && closing_date < as_of)
    return "open" if due_date <= as_of.advance(days: 45)

    "future"
  end
  private_class_method :compute_status

  def self.parse_date(value)
    return nil if value.blank?

    Date.parse(value.to_s)
  rescue ArgumentError
    nil
  end
  private_class_method :parse_date

  def self.parse_decimal(value)
    return nil if value.blank?

    BigDecimal(value.to_s)
  rescue ArgumentError
    nil
  end
  private_class_method :parse_decimal

  private
    def account_must_be_credit_card
      return if account.blank? || account.credit_card?

      errors.add(:account, :must_be_credit_card)
    end
end
