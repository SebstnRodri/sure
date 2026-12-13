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
    "pix" => [ "Transferência / Pix", "Pix Recebido" ],
    "same person transfer" => [ "Transferência / Pix" ],
    "credit card payment" => [ "Transferência / Pix" ],
    "salary" => [ "Salário", "Renda Extra" ],
    "income" => [ "Renda Extra" ],
    "refund" => [ "Estorno", "Renda Extra" ]
  }.freeze

  def initialize(categories)
    @by_normalized_name = {}
    Array(categories).each do |category|
      key = normalize(category.name)
      @by_normalized_name[key] ||= category.id
    end
  end

  def match(pluggy_category)
    normalized = normalize(pluggy_category)
    return nil if normalized.blank?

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
