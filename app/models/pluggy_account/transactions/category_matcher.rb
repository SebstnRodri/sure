# frozen_string_literal: true

# Maps Pluggy transaction categories (English and Portuguese taxonomy) to the
# family's existing Sure categories using normalized names and ordered aliases.
class PluggyAccount::Transactions::CategoryMatcher
  CATEGORY_ALIASES = {
    "pharmacy" => [ "Farmácia", "Saúde" ],
    "healthcare" => [ "Saúde", "Farmácia" ],
    "health" => [ "Saúde", "Farmácia" ],
    "medical" => [ "Saúde" ],
    "groceries" => [ "Supermercado", "Alimentação" ],
    "supermarket" => [ "Supermercado", "Alimentação" ],
    "eating out" => [ "Restaurante", "Lanches", "Alimentação" ],
    "restaurants" => [ "Restaurante", "Alimentação" ],
    "food" => [ "Alimentação", "Restaurante" ],
    "food and drinks" => [ "Alimentação", "Restaurante" ],
    "gas stations" => [ "Combustível", "Transporte" ],
    "fuel" => [ "Combustível", "Transporte" ],
    "vehicle maintenance" => [ "Manutenção Veículo", "Transporte" ],
    "automotive" => [ "Manutenção Veículo", "Transporte" ],
    "public transportation" => [ "Transporte Público", "Transporte" ],
    "taxi and ride-hailing" => [ "Aplicativo / Uber", "Transporte" ],
    "ridesharing" => [ "Aplicativo / Uber", "Transporte" ],
    "transportation" => [ "Transporte" ],
    "clothing" => [ "Vestuário", "Outros" ],
    "online shopping" => [ "Comércio / Outros", "Outros" ],
    "shopping" => [ "Comércio / Outros", "Outros" ],
    "electronics" => [ "Comércio / Outros", "Outros" ],
    "digital services" => [ "Serviços (Assinaturas)", "Assinaturas" ],
    "subscriptions" => [ "Assinaturas", "Serviços (Assinaturas)" ],
    "streaming" => [ "Assinaturas" ],
    "telecommunications" => [ "Assinaturas", "Moradia" ],
    "housing" => [ "Moradia" ],
    "rent" => [ "Moradia" ],
    "condominium" => [ "Condomínio", "Moradia" ],
    "utilities" => [ "Moradia" ],
    "water" => [ "Água / CAESB", "Moradia" ],
    "home maintenance" => [ "Manutenção / Ferragens", "Moradia" ],
    "travel" => [ "Hospedagem / Viagem", "Lazer" ],
    "lodging" => [ "Hospedagem / Viagem", "Lazer" ],
    "hotels" => [ "Hospedagem / Viagem", "Lazer" ],
    "leisure" => [ "Lazer" ],
    "entertainment" => [ "Lazer" ],
    "services" => [ "Serviços (Outros)", "Outros" ],
    "taxes" => [ "Impostos / Tarifas", "Outros" ],
    "bank fees" => [ "Tarifas / Juros", "Impostos / Tarifas", "Outros" ],
    "interest" => [ "Tarifas / Juros", "Outros" ],
    "transfers" => [ "Transferência / Pix", "Outros" ],
    "transfer - pix" => [ "Transferência / Pix", "Pix Recebido" ],
    "transfer - bank slip" => [ "Transferência / Pix", "Débito Automático", "Outros" ],
    "transfer - internal" => [ "Transferência / Pix", "Outros" ],
    "transfer - ted" => [ "Transferência / Pix", "Outros" ],
    "transfer - doc" => [ "Transferência / Pix", "Outros" ],
    "pix" => [ "Transferência / Pix", "Pix Recebido" ],
    "same person transfer" => [ "Transferência / Pix" ],
    "credit card payment" => [ "Transferência / Pix" ],
    "tax on financial operations" => [ "Impostos / Tarifas", "Tarifas / Juros", "Outros" ],
    "interests charged" => [ "Tarifas / Juros", "Impostos / Tarifas", "Outros" ],
    "late payment and overdraft costs" => [ "Tarifas / Juros", "Impostos / Tarifas", "Outros" ],
    "traffic tickets" => [ "Impostos / Tarifas", "Transporte", "Outros" ],
    "office supplies" => [ "Comércio / Outros", "Outros" ],
    "proceeds interests and dividends" => [ "Renda Extra" ],
    "houseware" => [ "Moradia", "Comércio / Outros", "Outros" ],
    "bicycle" => [ "Transporte", "Lazer" ],
    "school" => [ "Serviços (Outros)", "Outros" ],
    "education" => [ "Serviços (Outros)", "Outros" ],
    "accomodation" => [ "Hospedagem / Viagem", "Lazer" ],
    "accommodation" => [ "Hospedagem / Viagem", "Lazer" ],
    "tickets" => [ "Lazer" ],
    "sports goods" => [ "Lazer", "Comércio / Outros", "Outros" ],
    "bookstore" => [ "Lazer", "Comércio / Outros", "Outros" ],
    "electricity" => [ "Moradia" ],
    "internet" => [ "Assinaturas", "Serviços (Assinaturas)", "Moradia" ],
    "mobile" => [ "Assinaturas", "Serviços (Assinaturas)", "Moradia" ],
    "parking" => [ "Transporte" ],
    "tolls" => [ "Transporte" ],
    "delivery" => [ "Lanches", "Restaurante", "Alimentação" ],
    "coffee" => [ "Lanches", "Restaurante", "Alimentação" ],
    "bakery" => [ "Supermercado / Padaria", "Lanches", "Alimentação" ],
    "pets" => [ "Serviços (Outros)", "Comércio / Outros", "Outros" ],
    "beauty" => [ "Serviços (Outros)", "Comércio / Outros", "Outros" ],
    "insurance" => [ "Serviços (Outros)", "Transporte", "Outros" ],
    "loan" => [ "Tarifas / Juros", "Outros" ],
    "loans" => [ "Tarifas / Juros", "Outros" ],
    "financing" => [ "Tarifas / Juros", "Outros" ],
    "salary" => [ "Salário", "Renda Extra" ],
    "income" => [ "Renda Extra" ],
    "refund" => [ "Estorno", "Renda Extra" ]
  }.freeze

  def self.backfill_family!(family)
    total_matched = 0
    unmatched = Hash.new(0)

    family.accounts.find_each do |account|
      res = backfill_account!(account)
      total_matched += res[:matched]
      res[:unmatched].each { |cat, count| unmatched[cat] += count }
    end

    { matched: total_matched, unmatched: unmatched }
  end

  def self.backfill_account!(account)
    matcher = new(account.family.categories)
    matched = 0
    unmatched = Hash.new(0)

    entries = account.entries
      .where(entryable_type: "Transaction", source: "pluggy")
      .joins("INNER JOIN transactions ON transactions.id = entries.entryable_id")
      .where(transactions: { category_id: nil })
      .where.not(transactions: { kind: Transaction::UNCATEGORIZED_EXCLUDED_KINDS })
      .includes(:entryable)

    entries.find_each do |entry|
      tx = entry.transaction
      next if tx.nil? || tx.category_id.present? || tx.locked?(:category_id)

      pluggy_cat = tx.extra&.dig("pluggy", "category")
      next if pluggy_cat.blank?

      matched_id = matcher.match(pluggy_cat, amount: entry.amount)
      if matched_id.present?
        tx.enrich_attribute(:category_id, matched_id, source: "pluggy")
        matched += 1
      else
        unmatched[pluggy_cat] += 1
      end
    end

    { matched: matched, unmatched: unmatched }
  end

  def initialize(categories)
    @by_normalized_name = {}
    Array(categories).each do |category|
      key = normalize(category.name)
      @by_normalized_name[key] ||= category.id
    end
  end

  def match(pluggy_category, amount: nil)
    normalized = normalize(pluggy_category)
    return nil if normalized.blank?

    if %w[pix transfer\ -\ pix].include?(normalized) && amount.present? && amount.to_d.negative?
      [ "Pix Recebido", "Transferência / Pix" ].each do |candidate|
        matched_id = @by_normalized_name[normalize(candidate)]
        return matched_id if matched_id.present?
      end
    end

    return @by_normalized_name[normalized] if @by_normalized_name.key?(normalized)

    candidates = CATEGORY_ALIASES[normalized] || []
    candidates.each do |candidate|
      matched_id = @by_normalized_name[normalize(candidate)]
      return matched_id if matched_id.present?
    end

    nil
  end

  private
    def normalize(value)
      I18n.transliterate(value.to_s).downcase.squish
    end
end
