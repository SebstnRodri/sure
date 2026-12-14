# frozen_string_literal: true

class CreditCards::InstallmentsController < ApplicationController
  before_action :set_account
  before_action :set_installment, only: %i[update destroy]

  def create
    @installment = @account.credit_card_installments.build(installment_params)
    @installment.currency = @account.currency

    if @installment.save
      materialize_manual_card_balance!
      redirect_back fallback_location: cards_panel_path(tab: "installments"), notice: t(".created")
    else
      redirect_back fallback_location: cards_panel_path(tab: "installments"), alert: @installment.errors.full_messages.to_sentence
    end
  end

  def update
    case params[:action_type]
    when "advance"
      @installment.advance!
      materialize_manual_card_balance!
      redirect_back fallback_location: cards_panel_path(tab: "installments"), notice: t(".advanced")
    when "complete"
      @installment.update!(status: "completed")
      materialize_manual_card_balance!
      redirect_back fallback_location: cards_panel_path(tab: "installments"), notice: t(".completed")
    when "cancel"
      @installment.update!(status: "cancelled")
      materialize_manual_card_balance!
      redirect_back fallback_location: cards_panel_path(tab: "installments"), notice: t(".cancelled")
    else
      if @installment.update(installment_params)
        materialize_manual_card_balance!
        redirect_back fallback_location: cards_panel_path(tab: "installments"), notice: t(".updated")
      else
        redirect_back fallback_location: cards_panel_path(tab: "installments"), alert: @installment.errors.full_messages.to_sentence
      end
    end
  end

  def destroy
    @installment.destroy!
    materialize_manual_card_balance!
    redirect_back fallback_location: cards_panel_path(tab: "installments"), notice: t(".deleted")
  end

  private
    def set_account
      @account = Current.user.accessible_accounts.find(params[:account_id].presence || params[:credit_card_id])
      unless @account.credit_card? && @account.writable_by?(Current.user)
        redirect_to cards_panel_path(tab: "installments"), alert: t("cards_panel.errors.read_only")
      end
    end

    def set_installment
      @installment = @account.credit_card_installments.find(params[:id])
    end

    def installment_params
      params.require(:credit_card_installment).permit(
        :name,
        :installment_amount,
        :total_installments,
        :current_installment,
        :first_bill_date,
        :category_id,
        :notes
      )
    end

    def materialize_manual_card_balance!
      return unless @installment.manual_ledger_eligible?

      Balance::Materializer.new(@account, strategy: :forward).materialize_balances
    end
end
