# frozen_string_literal: true

require "test_helper"

class CreditCardsPanel::SummaryTest < ActiveSupport::TestCase
  test "builds overview, monthly bills, projection, and installments for family credit cards" do
    user = users(:family_admin)
    family = user.family
    account = accounts(:credit_card)
    account.update!(owner_id: user.id, balance: 1584.36)

    CreditCardBill.create!(
      account: account,
      external_id: "bill-jan",
      source: "pluggy",
      closing_date: Date.new(2027, 1, 6),
      due_date: Date.new(2027, 1, 13),
      total_amount: 1584.36,
      currency: account.currency,
      status: "open"
    )

    account.entries.create!(
      name: "NATURA PAY*NaturaS03/05",
      amount: 693.33,
      currency: account.currency,
      date: Date.new(2027, 1, 4),
      source: "pluggy",
      entryable: Transaction.new(extra: { "pluggy" => { "bill_id" => "bill-jan", "installment_number" => 3, "total_installments" => 5 } })
    )

    CreditCardInstallment.create!(
      account: account,
      name: "NATURA PAY*NaturaS",
      installment_amount: 693.33,
      currency: account.currency,
      total_installments: 5,
      current_installment: 3,
      first_bill_date: Date.new(2027, 1, 13),
      status: "active"
    )

    summary = CreditCardsPanel::Summary.new(family: family, user: user, as_of: Date.new(2026, 12, 13))

    assert summary.all_cards.any? { |c| c.id == account.id }
    assert summary.next_due_total >= BigDecimal("1584.36")
    assert_equal 5, summary.monthly_projection.size
    assert summary.active_installments.any? { |plan, _| plan.name == "NATURA PAY*NaturaS" }
  end
end
