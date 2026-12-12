# frozen_string_literal: true

class CreditCards::InstallmentsController < ApplicationController
  before_action :set_account
  before_action :set_installment, only: %i[update destroy]

  def create
    @installment = @account.credit_card_installments.build(installment_params)
    @installment.currency = @account.currency

    if @installment.save
      redirect_to account_path(@account, tab: "installments"), notice: t(".created")
    else
      redirect_to account_path(@account, tab: "installments"), alert: @installment.errors.full_messages.to_sentence
    end
  end

  def update
    case params[:action_type]
    when "advance"
      @installment.advance!
      redirect_to account_path(@account, tab: "installments"), notice: t(".advanced")
    when "complete"
      @installment.update!(status: "completed")
      redirect_to account_path(@account, tab: "installments"), notice: t(".completed")
    when "cancel"
      @installment.update!(status: "cancelled")
      redirect_to account_path(@account, tab: "installments"), notice: t(".cancelled")
    else
      if @installment.update(installment_params)
        redirect_to account_path(@account, tab: "installments"), notice: t(".updated")
      else
        redirect_to account_path(@account, tab: "installments"), alert: @installment.errors.full_messages.to_sentence
      end
    end
  end

  def destroy
    @installment.destroy!
    redirect_to account_path(@account, tab: "installments"), notice: t(".deleted")
  end

  private
    def set_account
      @account = Current.family.accounts.writable_by(Current.user).find(params[:credit_card_id] || params[:account_id])
      return if @account.credit_card?

      redirect_to account_path(@account), alert: t("credit_cards.installments.errors.credit_card_only")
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
end
