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

  test "reconcile_pluggy! keeps future installments active and advances when bill is paid" do
    create_pluggy_card_entry(name: "NATURA PAY*NaturaS01/05", amount: 693.33, date: Date.new(2026, 11, 4), meta: { "installment_number" => 1, "total_installments" => 5, "bill_post_date" => "2026-11-04" })
    create_pluggy_card_entry(name: "NATURA PAY*NaturaS02/05", amount: 693.33, date: Date.new(2026, 11, 6), meta: { "installment_number" => 2, "total_installments" => 5, "bill_post_date" => "2026-11-06" })
    create_pluggy_card_entry(name: "NATURA PAY*NaturaS03/05", amount: 693.33, date: Date.new(2027, 1, 4), meta: { "installment_number" => 3, "total_installments" => 5, "bill_post_date" => "2026-12-06" })
    create_pluggy_card_entry(name: "NATURA PAY*NaturaS04/05", amount: 693.33, date: Date.new(2027, 2, 4), meta: { "installment_number" => 4, "total_installments" => 5, "bill_post_date" => "2027-01-06" })
    create_pluggy_card_entry(name: "NATURA PAY*NaturaS05/05", amount: 693.33, date: Date.new(2027, 3, 4), meta: { "installment_number" => 5, "total_installments" => 5, "bill_post_date" => "2027-02-06" })
    create_pluggy_card_entry(name: "NATURA PAY*NaturaS04/04", amount: 369.02, date: Date.new(2027, 1, 4), meta: { "installment_number" => 4, "total_installments" => 4, "bill_post_date" => "2026-12-06" })
    create_pluggy_card_entry(name: "Pagamento recebido", amount: -2312.08, date: Date.new(2026, 12, 13))

    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.new(2026, 12, 13))

    plan_5 = @account.credit_card_installments.find_by!(total_installments: 5)
    assert plan_5.active?
    assert_equal 3, plan_5.current_installment
    assert_equal Date.new(2027, 1, 4), plan_5.first_bill_date
    assert_equal 3, plan_5.remaining_installments
    assert_equal BigDecimal("2079.99"), plan_5.remaining_amount

    plan_4 = @account.credit_card_installments.find_by!(total_installments: 4)
    assert plan_4.active?
    assert_equal 4, plan_4.current_installment

    create_pluggy_card_entry(name: "Pagamento recebido", amount: -1584.36, date: Date.new(2027, 1, 13))
    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.new(2027, 1, 13))

    assert_equal 4, plan_5.reload.current_installment
    assert_equal Date.new(2027, 2, 4), plan_5.first_bill_date
    assert plan_4.reload.completed?
  end

  test "reconcile_pluggy! merges truncated future labels and cent rounding" do
    create_pluggy_card_entry(name: "MERCADOLIVRE*MERCADOLIVRE", amount: 33.56, date: Date.new(2026, 9, 2), meta: { "installment_number" => 1, "total_installments" => 15, "bill_post_date" => "2026-09-02" })
    create_pluggy_card_entry(name: "MERCADOLIVRE*MERCADOLIVRE", amount: 33.46, date: Date.new(2026, 12, 2), meta: { "installment_number" => 4, "total_installments" => 15, "bill_post_date" => "2026-12-02" })
    create_pluggy_card_entry(name: "MERCADOLIVRE*MERC", amount: 33.46, date: Date.new(2026, 12, 28), meta: { "installment_number" => 5, "total_installments" => 15 })
    create_pluggy_card_entry(name: "MERCADOLIVRE*MERC", amount: 33.46, date: Date.new(2027, 10, 28), meta: { "installment_number" => 15, "total_installments" => 15 })
    create_pluggy_card_entry(name: "Pagamento recebido", amount: -450.95, date: Date.new(2026, 12, 8))

    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.new(2026, 12, 13))

    plans = @account.credit_card_installments.where("external_reference LIKE 'pluggy:%'")
    assert_equal 1, plans.count
    plan = plans.first
    assert plan.active?
    assert_equal "MERCADOLIVRE*MERCADOLIVRE", plan.name
    assert_equal 5, plan.current_installment
    assert_equal 11, plan.remaining_installments
    assert_equal BigDecimal("368.06"), plan.remaining_amount
  end

  test "reconcile_pluggy! uses bill_post_date when later than purchase date" do
    create_pluggy_card_entry(name: "MERCADOLIVRE*MRM", amount: 58.15, date: Date.new(2026, 11, 9), meta: { "installment_number" => 1, "total_installments" => 18, "bill_post_date" => "2026-12-02" })
    create_pluggy_card_entry(name: "MERCADOLIVRE*MRM", amount: 58.05, date: Date.new(2026, 12, 28), meta: { "installment_number" => 2, "total_installments" => 18 })
    create_pluggy_card_entry(name: "Pagamento recebido", amount: -250.74, date: Date.new(2026, 11, 10))

    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.new(2026, 11, 15))
    plan = @account.credit_card_installments.first
    assert_equal 1, plan.current_installment
    assert_equal Date.new(2026, 12, 2), plan.first_bill_date

    create_pluggy_card_entry(name: "Pagamento recebido", amount: -450.95, date: Date.new(2026, 12, 8))
    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.new(2026, 12, 13))
    assert_equal 2, plan.reload.current_installment
    assert_equal Date.new(2026, 12, 28), plan.first_bill_date
  end

  test "reconcile_pluggy! ignores refund credits as bill payments" do
    create_pluggy_card_entry(name: "NATURA PAY*NaturaS01/04", amount: 522.02, date: Date.new(2026, 12, 1), meta: { "installment_number" => 1, "total_installments" => 4, "bill_post_date" => "2026-12-01" })
    create_pluggy_card_entry(name: "CREDITO PROV CONTESTACAO", amount: -7.00, date: Date.new(2026, 12, 10))

    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.new(2026, 12, 13))

    plan = @account.credit_card_installments.first
    assert plan.active?
    assert_equal 1, plan.current_installment
  end

  test "reconcile_pluggy! preserves manual plans and user edits on reconciled plans" do
    manual = CreditCardInstallment.create!(
      account: @account,
      name: "Manual Purchase",
      installment_amount: 100,
      currency: @account.currency,
      total_installments: 3,
      current_installment: 1,
      first_bill_date: Date.new(2027, 1, 10)
    )
    e1 = create_pluggy_card_entry(name: "LOJA TESTE 01/03", amount: 150.00, date: Date.new(2026, 12, 1))
    category = @account.family.categories.first
    existing = CreditCardInstallment.create!(
      account: @account,
      name: "LOJA TESTE",
      installment_amount: 150.00,
      currency: @account.currency,
      total_installments: 3,
      current_installment: 1,
      first_bill_date: Date.new(2026, 12, 1),
      external_reference: "pluggy:legacy",
      source_entry: e1,
      category: category,
      notes: "Minha nota"
    )

    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.new(2026, 12, 13))

    assert CreditCardInstallment.exists?(manual.id)
    existing.reload
    assert_equal category.id, existing.category_id
    assert_equal "Minha nota", existing.notes
  end

  test "confirming a cc_payment transfer reconciles credit card installments" do
    create_pluggy_card_entry(name: "LOJA VIA TRANSFER 01/02", amount: 200.00, date: Date.current - 5.days, meta: { "installment_number" => 1, "total_installments" => 2 })
    create_pluggy_card_entry(name: "LOJA VIA TRANSFER 02/02", amount: 200.00, date: Date.current + 25.days, meta: { "installment_number" => 2, "total_installments" => 2 })

    CreditCardInstallment.reconcile_pluggy!(@account, as_of: Date.current - 6.days)
    plan = @account.credit_card_installments.find_by!("external_reference LIKE 'pluggy:%'")
    assert_equal 1, plan.current_installment

    outflow_entry = accounts(:depository).entries.create!(
      name: "Pagamento Fatura",
      date: Date.current,
      amount: 200.00,
      currency: @account.currency,
      entryable: Transaction.new
    )
    inflow_entry = @account.entries.create!(
      name: "Credit Card Credit",
      date: Date.current,
      amount: -200.00,
      currency: @account.currency,
      entryable: Transaction.new
    )
    transfer = Transfer.create!(
      inflow_transaction: inflow_entry.transaction,
      outflow_transaction: outflow_entry.transaction,
      status: "pending"
    )
    transfer.confirm!

    assert_equal 2, plan.reload.current_installment
    assert plan.active?
  end

  test "manual installment syncs entries to statement closing dates and updates balance without double counting" do
    today = Date.new(2026, 12, 14)
    @account.accountable.update!(statement_close_day: 20, due_day: 25)
    @account.entries.destroy_all

    source = @account.entries.create!(
      name: "655 PARC.1/5",
      amount: 100.99,
      currency: @account.currency,
      date: Date.new(2026, 11, 9),
      entryable: Transaction.new
    )
    @account.entries.create!(
      name: "Pagamento Fatura - Pix",
      amount: -100.99,
      currency: @account.currency,
      date: Date.new(2026, 12, 3),
      entryable: Transaction.new
    )

    travel_to today do
      plan = CreditCardInstallment.create!(
        account: @account,
        name: "655 PARC.",
        installment_amount: 100.99,
        currency: @account.currency,
        total_installments: 5,
        current_installment: 2,
        first_bill_date: Date.new(2026, 12, 25),
        source_entry: source
      )

      generated = @account.entries.where(source: "manual_installment").order(:date).to_a
      assert_equal 4, generated.size
      assert_equal [ "655 PARC. (2/5)", "655 PARC. (3/5)", "655 PARC. (4/5)", "655 PARC. (5/5)" ], generated.map(&:name)
      assert_equal [
        Date.new(2026, 12, 20),
        Date.new(2027, 1, 20),
        Date.new(2027, 2, 20),
        Date.new(2027, 3, 20)
      ], generated.map(&:date)
      assert_not generated.any?(&:linked?)

      Balance::Materializer.new(@account, strategy: :forward).materialize_balances
      @account.reload

      assert_equal BigDecimal("403.96"), @account.balance
      assert_equal BigDecimal("403.96"), @account.cash_balance
      assert_equal Money.new(0, @account.currency), @account.scheduled_entries_total_money
      assert_equal @account.balance_money, @account.projected_balance_money

      # Incremental sync on a subsequent day must not double-count future installments
      Balance::Materializer.new(@account, strategy: :forward, window_start_date: today).materialize_balances
      assert_equal BigDecimal("403.96"), @account.reload.balance

      # Advance removes only the advanced future entry; due entries remain if date <= as_of
      plan.advance!
      assert_equal 3, @account.entries.where(source: "manual_installment").count
      Balance::Materializer.new(@account, strategy: :forward).materialize_balances
      assert_equal BigDecimal("302.97"), @account.reload.balance

      # Completing ("Quitar") removes remaining future entries while preserving past entries
      generated_past = @account.entries.where(source: "manual_installment").order(:date).first
      generated_past.update!(date: Date.new(2026, 12, 10))
      plan.update!(status: "completed")
      remaining_entries = @account.entries.where(source: "manual_installment").to_a
      assert_equal [ generated_past.id ], remaining_entries.map(&:id)

      # Destroying removes all generated entries for the plan while keeping source_entry
      plan.destroy!
      assert_equal 0, @account.entries.where(source: "manual_installment").count
      assert Entry.exists?(source.id)
    end
  end

  test "does not generate manual installment entries for linked cards" do
    @account.account_providers.create!(
      provider_type: "PluggyAccount",
      provider: PluggyAccount.create!(
        pluggy_item: PluggyItem.create!(family: @account.family, pluggy_item_id: "item-1", client_id: "cid", client_secret: "csec"),
        account_id: "ext-1",
        name: "Linked Card",
        account_type: "CREDIT",
        current_balance: 0,
        currency: "BRL"
      )
    )

    CreditCardInstallment.create!(
      account: @account,
      name: "Compra Pluggy",
      installment_amount: 100,
      currency: @account.currency,
      total_installments: 3,
      current_installment: 1,
      first_bill_date: Date.new(2027, 1, 10)
    )

    assert_equal 0, @account.entries.where(source: "manual_installment").count
  end

  private
    def create_pluggy_card_entry(name:, amount:, date:, meta: nil)
      extra = meta ? { "pluggy" => meta } : {}
      @account.entries.create!(
        name: name,
        amount: amount,
        currency: @account.currency,
        date: date,
        source: "pluggy",
        entryable: Transaction.new(extra: extra)
      )
    end
end
