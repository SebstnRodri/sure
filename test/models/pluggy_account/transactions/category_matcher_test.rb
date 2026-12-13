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
end
