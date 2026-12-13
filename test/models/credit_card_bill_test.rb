# frozen_string_literal: true

require "test_helper"

class CreditCardBillTest < ActiveSupport::TestCase
  setup do
    @account = accounts(:credit_card)
  end

  test "sync_from_pluggy! upserts bills and marks paid via card payment entry" do
    @account.entries.create!(
      name: "Pagamento recebido",
      amount: -2312.08,
      currency: @account.currency,
      date: Date.new(2026, 12, 13),
      source: "pluggy",
      entryable: Transaction.new
    )

    bills_payload = [
      {
        "id" => "bill-dec-2026",
        "dueDate" => "2026-12-13T00:00:00.000Z",
        "billClosingDate" => "2026-12-06T00:00:00.000Z",
        "totalAmount" => 2312.08,
        "totalAmountCurrencyCode" => "BRL",
        "minimumPaymentAmount" => 231.21,
        "payments" => []
      },
      {
        "id" => "bill-jan-2027",
        "dueDate" => "2027-01-13T00:00:00.000Z",
        "billClosingDate" => "2027-01-06T00:00:00.000Z",
        "totalAmount" => 1584.36,
        "totalAmountCurrencyCode" => "BRL",
        "payments" => []
      }
    ]

    CreditCardBill.sync_from_pluggy!(@account, bills_payload, as_of: Date.new(2026, 12, 13))

    dec = @account.credit_card_bills.find_by!(external_id: "bill-dec-2026")
    assert dec.paid?
    assert_equal BigDecimal("2312.08"), dec.paid_amount

    jan = @account.credit_card_bills.find_by!(external_id: "bill-jan-2027")
    assert jan.open?
    assert_equal BigDecimal("1584.36"), jan.total_amount
  end
end
