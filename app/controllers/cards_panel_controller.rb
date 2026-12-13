# frozen_string_literal: true

class CardsPanelController < ApplicationController
  VALID_TABS = %w[overview bills installments reconciliation].freeze

  def show
    @tab = VALID_TABS.include?(params[:tab]) ? params[:tab] : "overview"
    @panel = CreditCardsPanel::Summary.new(
      family: Current.family,
      user: Current.user,
      account_id: params[:account_id],
      selected_card_id: params[:card_id],
      selected_bill_key: params[:bill_key]
    )
  end

  def confirm_transfer
    transfer = Transfer
      .joins(inflow_transaction: :entry)
      .where(entries: { account_id: Current.user.accessible_accounts.where(accountable_type: "CreditCard").select(:id) })
      .find(params[:transfer_id])

    unless transfer.to_account&.writable_by?(Current.user)
      redirect_to cards_panel_path(tab: "reconciliation"), alert: t("cards_panel.errors.read_only")
      return
    end

    transfer.confirm! if transfer.pending?
    redirect_to cards_panel_path(tab: "reconciliation", account_id: params[:account_id]), notice: t(".confirmed")
  end

  def reconcile
    Current.user.accessible_accounts.visible.where(accountable_type: "CreditCard").find_each do |account|
      next unless account.writable_by?(Current.user)

      CreditCardBill.refresh_payment_statuses!(account)
      CreditCardInstallment.reconcile_pluggy!(account)
    end

    redirect_to cards_panel_path(tab: params[:tab].presence || "reconciliation", account_id: params[:account_id]), notice: t(".reconciled")
  end
end
