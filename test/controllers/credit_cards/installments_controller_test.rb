# frozen_string_literal: true

require "test_helper"

class CreditCards::InstallmentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @account = accounts(:credit_card)
  end

  test "creates, advances, and destroys an installment plan" do
    assert_difference "CreditCardInstallment.count", 1 do
      post credit_card_installments_path(@account), params: {
        credit_card_installment: {
          name: "Geladeira",
          installment_amount: 300,
          current_installment: 1,
          total_installments: 6,
          first_bill_date: "2026-12-10"
        }
      }
    end
    assert_redirected_to account_path(@account, tab: "installments")

    plan = CreditCardInstallment.order(:created_at).last
    patch credit_card_installment_path(@account, plan, action_type: "advance")
    assert_redirected_to account_path(@account, tab: "installments")
    assert_equal 2, plan.reload.current_installment

    assert_difference "CreditCardInstallment.count", -1 do
      delete credit_card_installment_path(@account, plan)
    end
    assert_redirected_to account_path(@account, tab: "installments")
  end
end
