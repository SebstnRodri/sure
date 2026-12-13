# frozen_string_literal: true

class CreateCreditCardBills < ActiveRecord::Migration[8.1]
  def change
    create_table :credit_card_bills, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :account, null: false, foreign_key: true, type: :uuid
      t.string :external_id
      t.string :source, null: false, default: "manual"
      t.date :closing_date
      t.date :due_date, null: false
      t.decimal :total_amount, precision: 19, scale: 4, null: false, default: 0
      t.decimal :minimum_payment_amount, precision: 19, scale: 4
      t.decimal :paid_amount, precision: 19, scale: 4, null: false, default: 0
      t.string :currency, null: false, default: "BRL"
      t.string :status, null: false, default: "open"
      t.jsonb :raw_payload, default: {}, null: false

      t.timestamps
    end

    add_index :credit_card_bills, [ :account_id, :external_id ],
              unique: true,
              where: "external_id IS NOT NULL",
              name: "index_cc_bills_on_account_and_external_id"
    add_index :credit_card_bills, [ :account_id, :due_date ]
    add_check_constraint :credit_card_bills,
                         "status IN ('paid', 'closed', 'open', 'future')",
                         name: "chk_cc_bills_status"

    add_column :pluggy_accounts, :raw_bills_payload, :jsonb
  end
end
