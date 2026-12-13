# frozen_string_literal: true

require "test_helper"

class CreditCardInstallmentTest < ActiveSupport::TestCase
  setup do
    @account = accounts(:credit_card)
  end

  test "calculates remaining installments, remaining amount, and bill dates" do
    plan = CreditCardInstallment.create!(
      account: @account,
      name: "Notebook",
      installment_amount: 250.0,
      currency: @account.currency,
      total_installments: 10,
      current_installment: 4,
      first_bill_date: Date.new(2026, 12, 10)
    )

    assert_equal 7, plan.remaining_installments
    assert_equal BigDecimal("1750.0"), plan.remaining_amount
    assert_equal Date.new(2027, 6, 10), plan.last_bill_date
    assert_equal 7, plan.remaining_bill_dates.size
  end

  test "future_statement_totals aggregates active plans by month" do
    CreditCardInstallment.create!(
      account: @account,
      name: "Compra A",
      installment_amount: 100,
      currency: @account.currency,
      total_installments: 3,
      current_installment: 1,
      first_bill_date: Date.new(2026, 12, 10)
    )
    CreditCardInstallment.create!(
      account: @account,
      name: "Compra B",
      installment_amount: 50,
      currency: @account.currency,
      total_installments: 2,
      current_installment: 1,
      first_bill_date: Date.new(2026, 12, 10)
    )

    totals = CreditCardInstallment.future_statement_totals(@account, months: 4, as_of: Date.new(2026, 12, 1))
    assert_equal BigDecimal("150"), totals[Date.new(2026, 12, 1)][:total]
    assert_equal BigDecimal("150"), totals[Date.new(2027, 1, 1)][:total]
    assert_equal BigDecimal("100"), totals[Date.new(2027, 2, 1)][:total]
    assert_equal BigDecimal("0"), totals[Date.new(2027, 3, 1)][:total]
  end

  test "advance! increments current_installment and completes on final installment" do
    plan = CreditCardInstallment.create!(
      account: @account,
      name: "Fone",
      installment_amount: 80,
      currency: @account.currency,
      total_installments: 2,
      current_installment: 1,
      first_bill_date: Date.new(2026, 12, 10)
    )

    plan.advance!
    assert_equal 2, plan.current_installment
    assert_equal Date.new(2027, 1, 10), plan.first_bill_date
    assert plan.active?

    plan.advance!
    assert plan.completed?
    assert_equal 0, plan.remaining_installments
  end

  test "upsert_from_pluggy! creates and advances without duplicating" do
    plan1 = CreditCardInstallment.upsert_from_pluggy!(
      account: @account,
      entry: nil,
      name: "MERCADOLIVRE*MRM 1/18",
      amount: BigDecimal("58.15"),
      date: Date.new(2026, 11, 9),
      pluggy_metadata: { "installmentNumber" => 1, "totalInstallments" => 18, "billPostDate" => "2026-12-07" }
    )

    assert_not_nil plan1
    assert_equal 1, plan1.current_installment
    assert_equal 18, plan1.total_installments

    plan2 = CreditCardInstallment.upsert_from_pluggy!(
      account: @account,
      entry: nil,
      name: "MERCADOLIVRE*MRM 2/18",
      amount: BigDecimal("58.15"),
      date: Date.new(2026, 12, 9),
      pluggy_metadata: { "installmentNumber" => 2, "totalInstallments" => 18, "billPostDate" => "2027-01-07" }
    )

    assert_equal plan1.id, plan2.id
    assert_equal 2, plan2.current_installment
    assert_equal Date.new(2027, 1, 7), plan2.first_bill_date
  end

  test "upsert_from_pluggy! groups glued Itau suffixes and 1-cent rounding differences" do
    p1 = CreditCardInstallment.upsert_from_pluggy!(
      account: @account,
      entry: nil,
      name: "NATURA PAY*NaturaS01/04",
      amount: BigDecimal("522.02"),
      date: Date.new(2026, 10, 9),
      pluggy_metadata: { "installmentNumber" => 1, "totalInstallments" => 4, "billPostDate" => "2026-10-09" }
    )
    p2 = CreditCardInstallment.upsert_from_pluggy!(
      account: @account,
      entry: nil,
      name: "NATURA PAY*NaturaS03/04",
      amount: BigDecimal("522.01"),
      date: Date.new(2026, 12, 6),
      pluggy_metadata: { "installmentNumber" => 3, "totalInstallments" => 4, "billPostDate" => "2026-12-06" }
    )

    assert_equal p1.id, p2.id
    assert_equal "NATURA PAY*NaturaS", p2.name
    assert_equal 3, p2.current_installment
  end
end
