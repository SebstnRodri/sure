class CreateCreditCardInstallments < ActiveRecord::Migration[8.1]
  def change
    create_table :credit_card_installments, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :account, null: false, foreign_key: true, type: :uuid
      t.references :category, null: true, foreign_key: true, type: :uuid
      t.references :source_entry, null: true, foreign_key: { to_table: :entries, on_delete: :nullify }, type: :uuid
      t.string :name, null: false
      t.decimal :installment_amount, precision: 19, scale: 4, null: false
      t.string :currency, null: false, default: "BRL"
      t.integer :total_installments, null: false
      t.integer :current_installment, null: false, default: 1
      t.date :first_bill_date, null: false
      t.string :status, null: false, default: "active"
      t.string :external_reference
      t.text :notes

      t.timestamps
    end

    add_index :credit_card_installments, [ :account_id, :status ]
    add_index :credit_card_installments, [ :account_id, :external_reference ],
              unique: true,
              where: "external_reference IS NOT NULL",
              name: "index_cc_installments_on_account_and_ext_ref"
    add_check_constraint :credit_card_installments,
                         "installment_amount > 0",
                         name: "chk_cc_installments_amount_positive"
    add_check_constraint :credit_card_installments,
                         "total_installments >= 2",
                         name: "chk_cc_installments_total_min"
    add_check_constraint :credit_card_installments,
                         "current_installment >= 1 AND current_installment <= total_installments",
                         name: "chk_cc_installments_current_range"
    add_check_constraint :credit_card_installments,
                         "status IN ('active', 'completed', 'cancelled')",
                         name: "chk_cc_installments_status"
  end
end
