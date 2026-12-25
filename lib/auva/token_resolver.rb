# frozen_string_literal: true

module Auva
  # Turns references and W3C Design Tokens (DTCG) values into the plain values
  # that ThemeBuilder validates. Paths stay the same, so errors keep their line.
  class TokenResolver
    CATEGORIES = %w[colors typography spacing radii shadows motion syntax].freeze
    REFERENCE = /\A\{([^{}]+)\}\z/
    QUANTITY = /\A([+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:[eE][+-]?\d+)?)(px|rem|ms|s)\z/
    UNITS = {"px" => 1, "rem" => 16, "ms" => 0.001, "s" => 1}.freeze
    EASINGS = {
      [0, 0, 1, 1] => "linear", [0.42, 0, 1, 1] => "ease_in",
      [0, 0, 0.58, 1] => "ease_out", [0.42, 0, 0.58, 1] => "ease_in_out"
    }.freeze
    SHADOW_KEYS = {"offsetX" => "x", "offsetY" => "y"}.freeze
    MAX_REFERENCES = 100

    def initialize(tokens, &error)
      @tokens, @error = tokens, error
      @referenced = {}
      @resolved = {}
      @resolving = []
    end

    def call
      result = CATEGORIES.filter_map { |name| [name, plain(@tokens[name], [name], name)] if @tokens.key?(name) }.to_h
      # Groups outside the theme supply values to it, such as a palette.
      others = @tokens.reject { |name, group| CATEGORIES.include?(name) || name.start_with?("$") || source?(name, group) }
      others.merge(result)
    end

    private

    def source?(name, group) = group.is_a?(Hash) && (@referenced[name] || token_group?(group))
    def token_group?(group) = group.key?("$value") || group.each_value.any? { |child| child.is_a?(Hash) && token_group?(child) }

    def plain(value, path, category)
      case value
      when Hash
        return plain(value["$value"], path + ["$value"], category) if value.key?("$value")
        return color(value, path) if value.key?("colorSpace")
        return quantity(value["value"], value["unit"], path, category) if value.keys.sort == %w[unit value]

        value.reject { |key, _child| key.start_with?("$") }.to_h do |key, child|
          name = category == "shadows" ? SHADOW_KEYS.fetch(key, key) : key
          [name, plain(child, path + [key], category)]
        end
      when String
        if (match = REFERENCE.match(value)) then reference(match[1], path, category)
        elsif %w[spacing radii shadows motion].include?(category) || path[1].to_s.start_with?("size_")
          (match = QUANTITY.match(value)) ? quantity(Float(match[1]), match[2], path, category) : value
        else value
        end
      when Array then list(value, path, category)
      else value
      end
    end

    def reference(name, path, category)
      key = [name, category]
      return @resolved[key] if @resolved.key?(key)
      fail_at("circular reference {#{name}}", path) if @resolving.include?(key)
      fail_at("more than #{MAX_REFERENCES} nested references", path) if @resolving.length >= MAX_REFERENCES

      target = name.split(".")
      value = target.reduce(@tokens) do |group, part|
        fail_at("unknown reference {#{name}}", path) unless group.is_a?(Hash) && group.key?(part)
        group[part]
      end
      @referenced[target.first] = true
      @resolving.push(key)
      @resolved[key] = plain(value, target, category)
    ensure
      @resolving.pop if @resolving.last.equal?(key)
    end

    def list(values, path, category)
      case category
      when "typography" then plain(values.first, path, category)
      when "shadows"
        fail_at("Zaniah draws one shadow per token", path) unless values.length == 1
        plain(values.first, path, category)
      when "motion"
        EASINGS.fetch(values) { fail_at("easing must match linear, ease_in, ease_out, or ease_in_out", path) }
      else values
      end
    end

    def quantity(value, unit, path, category)
      units = category == "motion" ? %w[ms s] : %w[px rem]
      fail_at("expected a number with the unit #{units.join(" or ")}", path) unless
        value.is_a?(Numeric) && value.finite? && units.include?(unit)
      result = value * UNITS.fetch(unit)
      result.to_i == result ? result.to_i : result
    end

    def color(value, path)
      name, alpha = value["colorSpace"], value.fetch("alpha", 1)
      fail_at("expected an alpha from 0 to 1", path) unless alpha.is_a?(Numeric) && alpha.between?(0, 1)
      # The author's own fallback shows a color that sRGB may not have.
      return Zaniah::Color.parse(value["hex"]).with_alpha(alpha) if name != "srgb" && value["hex"].is_a?(String)

      components = Array(value["components"]).map { |component| component == "none" ? 0 : component }
      valid = components.length == 3 && components.all? { |component| component.is_a?(Numeric) && component.abs <= 1000 }
      valid &&= components.all? { |component| component.between?(0, 1) } if name == "srgb"
      channels = ColorSpace.to_srgb(name, components) if valid
      return Zaniah::Color.new(*channels, alpha.to_f) if channels
      return Zaniah::Color.parse(value["hex"]).with_alpha(alpha) if value["hex"].is_a?(String)

      fail_at("expected three components of a W3C color space, or a hex fallback", path)
    rescue ArgumentError
      fail_at("invalid color", path)
    end

    def fail_at(message, path) = @error.call(message, path)
  end
end
