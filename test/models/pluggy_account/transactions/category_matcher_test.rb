# frozen_string_literal: true

require "test_helper"

class PluggyAccount::Transactions::CategoryMatcherTest < ActiveSupport::TestCase
  FakeCategory = Struct.new(:id, :name)

  setup do
    @categories = [
      FakeCategory.new("c-farm", "Farmácia"),
      FakeCategory.new("c-sup", "Supermercado"),
      FakeCategory.new("c-comb", "Combustível"),
      FakeCategory.new("c-rest", "Restaurante"),
      FakeCategory.new("c-manut", "Manutenção Veículo"),
      FakeCategory.new("c-vest", "Vestuário"),
      FakeCategory.new("c-transp", "Transporte Público"),
      FakeCategory.new("c-com", "Comércio / Outros")
    ]
    @matcher = PluggyAccount::Transactions::CategoryMatcher.new(@categories)
  end

  test "matches Pluggy English categories to Brazilian family categories" do
    assert_equal "c-farm", @matcher.match("Pharmacy")
    assert_equal "c-sup", @matcher.match("Groceries")
    assert_equal "c-comb", @matcher.match("Gas stations")
    assert_equal "c-rest", @matcher.match("Eating out")
    assert_equal "c-manut", @matcher.match("Vehicle maintenance")
    assert_equal "c-vest", @matcher.match("Clothing")
    assert_equal "c-transp", @matcher.match("Public transportation")
    assert_equal "c-com", @matcher.match("Online shopping")
    assert_equal "c-com", @matcher.match("Shopping")
  end

  test "matches exact diacritic-insensitive names and returns nil for unknown" do
    assert_equal "c-farm", @matcher.match("farmacia")
    assert_nil @matcher.match("Something Completely Unknown")
    assert_nil @matcher.match(nil)
  end

  test "matches expanded Brazilian Pluggy taxonomy and PIX inflow vs outflow" do
    categories = @categories + [
      FakeCategory.new("c-pix-out", "Transferência / Pix"),
      FakeCategory.new("c-pix-in", "Pix Recebido"),
      FakeCategory.new("c-imp", "Impostos / Tarifas"),
      FakeCategory.new("c-juros", "Tarifas / Juros"),
      FakeCategory.new("c-mor", "Moradia"),
      FakeCategory.new("c-hosp", "Hospedagem / Viagem"),
      FakeCategory.new("c-renda", "Renda Extra"),
      FakeCategory.new("c-serv", "Serviços (Outros)"),
      FakeCategory.new("c-lazer", "Lazer"),
      FakeCategory.new("c-transp-geral", "Transporte")
    ]
    matcher = PluggyAccount::Transactions::CategoryMatcher.new(categories)

    assert_equal "c-pix-out", matcher.match("Transfer - PIX", amount: 100)
    assert_equal "c-pix-in", matcher.match("Transfer - PIX", amount: -100)
    assert_equal "c-pix-out", matcher.match("Transfer - Bank Slip")
    assert_equal "c-imp", matcher.match("Tax on financial operations")
    assert_equal "c-juros", matcher.match("Interests charged")
    assert_equal "c-juros", matcher.match("Late payment and overdraft costs")
    assert_equal "c-imp", matcher.match("Traffic tickets")
    assert_equal "c-hosp", matcher.match("Accomodation")
    assert_equal "c-mor", matcher.match("Houseware")
    assert_equal "c-mor", matcher.match("Electricity")
    assert_equal "c-renda", matcher.match("Proceeds interests and dividends")
    assert_equal "c-com", matcher.match("Office supplies")
    assert_equal "c-serv", matcher.match("School")
    assert_equal "c-lazer", matcher.match("Tickets")
    assert_equal "c-lazer", matcher.match("Bookstore")
    assert_equal "c-lazer", matcher.match("Sports goods")
    assert_equal "c-transp-geral", matcher.match("Bicycle")
  end

  test "backfill_account! categorizes uncategorized Pluggy entries without overwriting existing or locked ones" do
    account = accounts(:depository)
    family = account.family
    farm_cat = family.categories.create!(name: "Farmácia")
    other_cat = family.categories.create!(name: "Revenda de Produtos")

    uncat = account.entries.create!(
      name: "DROGARIA TESTE",
      amount: 50,
      currency: account.currency,
      date: Date.current,
      source: "pluggy",
      entryable: Transaction.new(extra: { "pluggy" => { "category" => "Pharmacy" } })
    )
    already_set = account.entries.create!(
      name: "NATURA",
      amount: 100,
      currency: account.currency,
      date: Date.current,
      source: "pluggy",
      entryable: Transaction.new(category: other_cat, extra: { "pluggy" => { "category" => "Pharmacy" } })
    )
    locked_tx = Transaction.new(extra: { "pluggy" => { "category" => "Pharmacy" } })
    locked_entry = account.entries.create!(
      name: "LOCKED TX",
      amount: 20,
      currency: account.currency,
      date: Date.current,
      source: "pluggy",
      entryable: locked_tx
    )
    locked_tx.lock_attr!(:category_id)

    excluded = account.entries.create!(
      name: "CC PAYMENT",
      amount: 200,
      currency: account.currency,
      date: Date.current,
      source: "pluggy",
      entryable: Transaction.new(kind: "cc_payment", extra: { "pluggy" => { "category" => "Credit card payment" } })
    )

    result = PluggyAccount::Transactions::CategoryMatcher.backfill_account!(account)

    assert_equal 1, result[:matched]
    assert_equal farm_cat.id, uncat.transaction.reload.category_id
    assert_equal other_cat.id, already_set.transaction.reload.category_id
    assert_nil locked_entry.transaction.reload.category_id
    assert_nil excluded.transaction.reload.category_id
  end
end
