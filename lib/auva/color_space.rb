# frozen_string_literal: true

module Auva
  # Converts the color spaces of the W3C Design Tokens color module to sRGB, with the
  # definitions of CSS Color 4. Colors that sRGB cannot show are clipped, as in browsers.
  module ColorSpace
    D50 = [0.3457 / 0.3585, 1.0, (1.0 - 0.3457 - 0.3585) / 0.3585].freeze
    D50_TO_D65 = [
      [0.955473421488075, -0.02309845494876471, 0.06325924320057072],
      [-0.0283697093338637, 1.0099953980813041, 0.021041441191917323],
      [0.012314014864481998, -0.020507649298898964, 1.330365926242124]
    ].freeze
    XYZ_TO_SRGB = [
      [12831 / 3959.0, -329 / 214.0, -1974 / 3959.0],
      [-851781 / 878810.0, 1648619 / 878810.0, 36519 / 878810.0],
      [705 / 12673.0, -2585 / 12673.0, 705 / 667.0]
    ].freeze
    P3_TO_XYZ = [
      [608311 / 1250200.0, 189793 / 714400.0, 198249 / 1000160.0],
      [35783 / 156275.0, 247089 / 357200.0, 198249 / 2500400.0],
      [0.0, 32229 / 714400.0, 5220557 / 5000800.0]
    ].freeze
    A98_TO_XYZ = [
      [573536 / 994567.0, 263643 / 1420810.0, 187206 / 994567.0],
      [591459 / 1989134.0, 6239551 / 9945670.0, 374412 / 4972835.0],
      [53769 / 1989134.0, 351524 / 4972835.0, 4929758 / 4972835.0]
    ].freeze
    REC2020_TO_XYZ = [
      [63426534 / 99577255.0, 20160776 / 139408157.0, 47086771 / 278816314.0],
      [26158966 / 99577255.0, 472592308 / 697040785.0, 8267143 / 139408157.0],
      [0.0, 19567812 / 697040785.0, 295819943 / 278816314.0]
    ].freeze
    PROPHOTO_TO_XYZ_D50 = [
      [0.7977666449006423, 0.13518129740053308, 0.0313477341283922],
      [0.2880748288194013, 0.711835234241873, 0.00008993693872564],
      [0.0, 0.0, 0.8251046025104602]
    ].freeze
    OKLAB_TO_LMS = [
      [1.0, 0.3963377773761749, 0.2158037573099136],
      [1.0, -0.1055613458156586, -0.0638541728258133],
      [1.0, -0.0894841775298119, -1.2914855480194092]
    ].freeze
    LMS_TO_XYZ = [
      [1.2268798758459243, -0.5578149944602171, 0.2813910456659647],
      [-0.0405757452148008, 1.112286803280317, -0.0717110580655164],
      [-0.0763729366746601, -0.4214933324022432, 1.5869240198367816]
    ].freeze
    SRGB_TO_LMS = [
      [0.4122214708, 0.5363325363, 0.0514459929],
      [0.2119034982, 0.6806995451, 0.1073969566],
      [0.0883024619, 0.2817188376, 0.6299787005]
    ].freeze
    LMS_TO_OKLAB = [
      [0.2104542553, 0.7936177850, -0.0040720468],
      [1.9779984951, -2.4285922050, 0.4505937099],
      [0.0259040371, 0.7827717662, -0.8086757660]
    ].freeze
    private_constant(*constants)

    module_function

    # Three sRGB channels from 0 to 1, or nil for an unknown color space.
    def to_srgb(name, components)
      channels = case name
      when "srgb" then components
      when "srgb-linear" then components.map { |channel| encode(channel) }
      when "hsl" then hsl(*components)
      when "hwb" then hwb(*components)
      when "lab" then xyz_d50(lab(*components))
      when "lch" then xyz_d50(lab(*rectangular(*components)))
      when "oklab" then xyz(oklab(components))
      when "oklch" then xyz(oklab(rectangular(*components)))
      when "display-p3" then xyz(multiply(P3_TO_XYZ, components.map { |channel| decode(channel) }))
      when "a98-rgb" then xyz(multiply(A98_TO_XYZ, components.map { |channel| power(channel, 563 / 256.0) }))
      when "rec2020" then xyz(multiply(REC2020_TO_XYZ, components.map { |channel| power(channel, 2.4) }))
      when "prophoto-rgb"
        xyz_d50(multiply(PROPHOTO_TO_XYZ_D50, components.map { |channel| channel.abs <= 16 / 512.0 ? channel / 16.0 : power(channel, 1.8) }))
      when "xyz-d65" then xyz(components)
      when "xyz-d50" then xyz_d50(components)
      end
      channels&.map { |channel| channel.to_f.clamp(0.0, 1.0) }
    end

    # The lightness, a, and b of sRGB channels from 0 to 1.
    def srgb_to_oklab(channels)
      multiply(LMS_TO_OKLAB, multiply(SRGB_TO_LMS, channels.map { |channel| decode(channel) }).map { |value| Math.cbrt(value) })
    end

    def multiply(matrix, vector) = matrix.map { |row| row.zip(vector).sum { |factor, value| factor * value } }
    def power(value, exponent) = value.negative? ? -((-value)**exponent) : value**exponent
    def decode(value) = value.abs <= 0.04045 ? value / 12.92 : power((value.abs + 0.055) / 1.055, 2.4) * (value <=> 0)
    def encode(value) = value.abs <= 0.0031308 ? value * 12.92 : (1.055 * value.abs**(1 / 2.4) - 0.055) * (value <=> 0)
    def xyz(values) = multiply(XYZ_TO_SRGB, values).map { |channel| encode(channel) }
    def xyz_d50(values) = xyz(multiply(D50_TO_D65, values))

    def rectangular(lightness, chroma, hue)
      angle = hue * Math::PI / 180
      [lightness, chroma * Math.cos(angle), chroma * Math.sin(angle)]
    end

    def lab(lightness, a, b)
      middle = (lightness + 16) / 116.0
      [middle + a / 500.0, middle, middle - b / 200.0].zip(D50).map do |value, white|
        white * (value > 6 / 29.0 ? value**3 : (value - 4 / 29.0) * 108 / 841)
      end
    end

    def oklab(values) = multiply(LMS_TO_XYZ, multiply(OKLAB_TO_LMS, values).map { |value| value**3 })

    def hsl(hue, saturation, lightness)
      lightness /= 100.0
      amount = saturation / 100.0 * [lightness, 1 - lightness].min
      [0, 8, 4].map do |offset|
        position = (offset + hue / 30.0) % 12
        lightness - amount * [position - 3, 9 - position, 1].min.clamp(-1, 1)
      end
    end

    def hwb(hue, white, black)
      sum = white + black
      return Array.new(3, white / sum.to_f) if sum >= 100

      hsl(hue, 100, 50).map { |channel| (channel * (100 - sum) + white) / 100.0 }
    end
    private_class_method :multiply, :power, :decode, :encode, :xyz, :xyz_d50, :rectangular, :lab, :oklab, :hsl, :hwb
  end
end
