# frozen_string_literal: true

require "test_helper"

class CreditCards::InstallmentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:family_admin)
    sign_in @user
    @account = accounts(:credit_card)
    @account.update!(owner_id: @user.id, balance: 0)
    @account.accountable.update!(statement_close_day: 20, due_day: 25)
    @account.entries.destroy_all
  end

  test "create, advance, complete, and destroy update manual card entries and balance immediately" do
    travel_to Date.new(2026, 12, 14) do
      post credit_card_installments_url(@account), params: {
        credit_card_installment: {
          name: "Notebook",
          installment_amount: "200.00",
          total_installments: 3,
          current_installment: 1,
          first_bill_date: "2026-12-25"
        }
      }
      assert_redirected_to cards_panel_url(tab: "installments")

      plan = @account.credit_card_installments.last
      assert_equal 3, @account.entries.where(source: "manual_installment").count
      assert_equal BigDecimal("600.00"), @account.reload.balance

      patch credit_card_installment_url(@account, plan, action_type: "advance")
      assert_redirected_to cards_panel_url(tab: "installments")
      assert_equal 2, @account.entries.where(source: "manual_installment").count
      assert_equal BigDecimal("400.00"), @account.reload.balance

      patch credit_card_installment_url(@account, plan, action_type: "complete")
      assert_redirected_to cards_panel_url(tab: "installments")
      assert_equal 0, @account.entries.where(source: "manual_installment").count
      assert_equal BigDecimal("0"), @account.reload.balance

      delete credit_card_installment_url(@account, plan)
      assert_redirected_to cards_panel_url(tab: "installments")
      assert_not CreditCardInstallment.exists?(plan.id)
    end
  end
end
