# frozen_string_literal: true

require "tempfile"
require "fileutils"
require "stringio"
require "json"

RSpec.describe Auva do
  let(:tokens) do
    Tempfile.new(["tokens", ".jsonc"]).tap do |file|
      file.write(<<~JSONC)
        {
          // comments are valid JSONC
          "extends": "light",
          "colors": { "accent": "#245b9b" },
          "motion": { "reduced": true }
        }
      JSONC
      file.close
    end
  end

  it "loads JSONC tokens into a theme" do
    theme = Auva.load(tokens.path)
    expect(theme).to be_a(Zaniah::Theme)
    expect(theme.colors.accent).to eq(Zaniah::Color.parse("#245b9b"))
    expect(theme.motion.reduced?).to be(true)
  ensure
    tokens&.unlink
  end

  it "accepts every Zaniah syntax token and inherits unspecified ones" do
    names = %w[keyword string comment number function type constant punctuation operator variable text]
    file = Tempfile.new(["syntax", ".jsonc"])
    file.write(JSON.generate("extends" => "light", "syntax" => names.to_h { |name| [name, "#123456"] }))
    file.close

    theme = Auva.load(file.path)

    expect(theme.syntax.members.map(&:to_s)).to eq(names)
    names.each { |name| expect(theme.syntax.public_send(name)).to eq(Zaniah::Color.parse("#123456")) }
    expect(Auva.builtin("light").syntax.keyword).not_to eq(theme.syntax.keyword)
    File.write(file.path, JSON.generate("extends" => "light", "syntax" => {"keyword" => "#123456"}))
    partial = Auva.load(file.path)
    expect(partial.syntax.string).to eq(Auva.builtin("light").syntax.string)
  ensure
    file&.unlink
  end

  it "reports unknown and invalid syntax colors with their token locations" do
    file = Tempfile.new(["syntax", ".jsonc"])
    file.write("{\n  \"syntax\": { \"keyword\": \"not-a-color\" }\n}\n")
    file.close
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /invalid color \(line 2: syntax.keyword\)/)
    File.write(file.path, "{\n  \"syntax\": { \"unknown\": \"#fff\" }\n}\n")
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /unknown token.*line 2: syntax.unknown/)
  ensure
    file&.unlink
  end

  def load_tokens(source)
    Tempfile.create(["tokens", ".jsonc"]) do |file|
      file.binmode
      file.write(source)
      file.close
      Auva.load(file.path)
    end
  end

  it "resolves references and W3C design token values" do
    theme = load_tokens(<<~JSONC)
      {
        "$schema": "https://www.designtokens.org/schemas/2025.10/format.json",
        "palette": {
          "$type": "color",
          "blue": { "$value": { "colorSpace": "srgb", "components": [0, "none", 1], "alpha": 0.5 } },
          "wide": { "$value": { "colorSpace": "oklch", "components": [0.6, 0.2, 250], "hex": "#123456" } }
        },
        "gap": { "$value": { "value": 1.25, "unit": "rem" }, "$description": "Page gutter" },
        "plain": { "gray": "#808080" },
        "colors": {
          "$type": "color",
          "accent": { "$value": "{palette.blue}" },
          "border_focus": "{colors.accent}",
          "info": "{palette.wide}",
          "text_muted": "{plain.gray}"
        },
        "typography": {
          "font_sans": { "$type": "fontFamily", "$value": ["Inter", "sans-serif"] },
          "size_md": { "$value": "15px" }
        },
        "spacing": { "4": "{gap}" },
        "shadows": { "md": { "$value": { "color": "{palette.wide}", "offsetX": "0px", "offsetY": { "value": 4, "unit": "px" }, "blur": "12px" } } },
        "motion": {
          "duration_base": { "$value": { "value": 250, "unit": "ms" } },
          "easing_standard": { "$type": "cubicBezier", "$value": [0.42, 0, 1, 1] }
        }
      }
    JSONC
    expect(theme.colors.accent).to eq(Zaniah::Color.new(0.0, 0.0, 1.0, 0.5))
    expect(theme.colors.border_focus).to eq(theme.colors.accent)
    expect(theme.colors.info).to eq(Zaniah::Color.parse("#123456"))
    expect(theme.colors.text_muted).to eq(Zaniah::Color.parse("#808080"))
    expect(theme.typography).to have_attributes(font_sans: "Inter", size_md: 15)
    expect(theme.spacing[4]).to eq(20)
    expect(theme.shadows[:md]).to have_attributes(x: 0, y: 4, blur: 12, color: Zaniah::Color.parse("#123456"))
    expect(theme.motion).to have_attributes(duration_base: 0.25, easing_standard: :ease_in)
  end

  # Greens of the Web Platform Tests for CSS Color 4, and of ITU-R BT.2087 for rec2020.
  it "converts every W3C color space to sRGB" do
    {
      "srgb-linear" => [0, 0.21586, 0], "hsl" => [120, 100, 25.1], "hwb" => [120, 0, 49.8],
      "lab" => [46.2775, -47.5621, 48.5837], "lch" => [46.2775, 67.9892, 134.3912],
      "oklab" => [0.51975, -0.1403, 0.10768], "oklch" => [0.51975, 0.17686, 142.495],
      "display-p3" => [0.21604, 0.49418, 0.13151], "a98-rgb" => [0.281363, 0.498012, 0.116746],
      "prophoto-rgb" => [0.230479, 0.395789, 0.129968], "rec2020" => [0.332322, 0.509792, 0.191779],
      "xyz-d50" => [0.08312, 0.154746, 0.020961], "xyz-d65" => [0.07719, 0.15438, 0.02573]
    }.each do |space, components|
      color = load_tokens(JSON.generate(colors: {text: {"$value" => {colorSpace: space, components: components}}})).colors.text
      expect(color.to_a.map { |channel| (channel * 255).round }).to eq([0, 128, 0, 255]), space
    end
    wide = load_tokens(%({"colors": {"text": {"$value": {"colorSpace": "display-p3", "components": [1, 0, 0]}}}})).colors.text
    expect(wide.to_a).to eq([1.0, 0.0, 0.0, 1.0])
  end

  it "locates references and values that it cannot resolve" do
    chain = (0..150).map { |index| %("c#{index}": {"$value": "{c#{index + 1}}"}) }.join(",")
    {
      %({\n"colors": {"text": "{palette.ink}"}}) => /unknown reference \{palette\.ink\} \(line 2: colors\.text\)/,
      %({"a": {"$value": "{b}"}, "b": {"$value": "{a}"}, "colors": {"text": "{a}"}}) => /circular reference \{a\}/,
      %({#{chain}, "colors": {"text": "{c0}"}}) => /more than 100 nested references/,
      %({"spacing": {"4": "20ms"}}) => /number with the unit px or rem/,
      %({"motion": {"easing_standard": [0.1, 0.2, 0.3, 0.4]}}) => /easing must match/,
      %({"shadows": {"md": [{"y": 1}, {"y": 2}]}}) => /one shadow per token/,
      %({"colors": {"text": {"$value": {"colorSpace": "oklch", "components": [1, 0]}}}}) => /three components/,
      %({"colors": {"text": {"$value": {"colorSpace": "cmyk", "components": [1, 0, 0]}}}}) => /hex fallback/,
      %({"colors": {"text": {"$value": {"colorSpace": "srgb", "components": [1, 0, 0], "alpha": 2}}}}) => /alpha from 0 to 1/,
      %({"colours": {"text": "#fff"}}) => /unknown token category: colours/,
      %({"colors": {"text": {"$value": {"nested": "#fff"}}}}) => /invalid color/
    }.each { |source, message| expect { load_tokens(source) }.to raise_error(Auva::Error, message) }
  end

  it "reports unknown keys with a source line" do
    file = Tempfile.new(["tokens", ".jsonc"])
    file.write("{\n  \"colors\": { \"typo\": \"#fff\" }\n}\n")
    file.close
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /line 2/)
  ensure
    file&.unlink
  end

  def load_source(source)
    Tempfile.create(["tokens", ".jsonc"]) do |file|
      file.binmode
      file.write(source)
      file.close
      Auva.load(file.path)
    end
  end

  it "rejects malformed JSONC instead of loading what could be recovered" do
    expect { load_source('{"extends":"light","colors":{"accent":"#fff"') }.to raise_error(Auva::Error, /Expected }.*line 1/)
    expect { load_source("{}\ntrailing") }.to raise_error(Auva::Error, /line 2/)
    expect { load_source("{\"a\xff\":1}".b) }.to raise_error(Auva::Error, /UTF-8/)
    expect(load_source("// comment\n{\"extends\":\"light\",}")).to eq(Zaniah::Theme.light)
  end

  it "locates an unknown base theme" do
    expect { load_source("{\n\"extends\":\"nope\"}") }.to raise_error(Auva::Error, /extends must be dark.*line 2: extends/)
    expect(load_source('{"extends":null}')).to eq(Zaniah::Theme.dark)
  end

  it "rejects values that Zaniah cannot render" do
    {
      '{"shadows":{"sm":{"x":"a"}}}' => /finite number.*shadows.sm.x/,
      '{"shadows":{"sm":{"blur":-1}}}' => /nonnegative.*shadows.sm.blur/,
      '{"spacing":{"4":1e400}}' => /finite number.*spacing.4/,
      '{"typography":{"size_md":0}}' => /typography.size_md/,
      '{"motion":{"easing_standard":"bogus"}}' => /motion.easing_standard/
    }.each { |source, message| expect { load_source(source) }.to raise_error(Auva::Error, message) }
  end

  it "computes the known black and white ratio" do
    expect(Zaniah::Color.parse("#000").contrast_ratio(Zaniah::Color.parse("#fff"))).to eq(21.0)
  end

  it "composites transparent colors before measuring contrast" do
    theme = load_source('{"extends":"light","colors":{"background":"#fff","text":"#00000080","surface":"#00000000"}}')
    results = Auva.contrast(theme, pairs: [%w[text background], %w[text surface], %w[background background]])
    grey = Zaniah::Color.new(127 / 255.0, 127 / 255.0, 127 / 255.0, 1.0)
    expect(results[0].ratio).to be_within(0.001).of(grey.contrast_ratio("#fff"))
    expect(results[1].ratio).to be_within(0.001).of(results[0].ratio)
    expect(results[2].ratio).to eq(1.0)
  end

  it "suggests the nearest readable color for a pair that fails" do
    theme = load_source('{"extends":"light","colors":{"background":"#fff","text":"#999","accent":"#f97316","border":"#0000ff","surface":"#000"}}')
    results = Auva.contrast(theme, pairs: [%w[text background], %w[accent background], %w[border surface], %w[surface background]])
    expect(results.map(&:suggestion)).to match(["#757575", /\A#c[0-9a-f]{5}\z/, /ff\z/, nil])
    expect(Zaniah::Color.parse(results[1].suggestion).contrast_ratio("#fff")).to be_between(4.5, 4.7)
    expect(Zaniah::Color.parse(results[2].suggestion).contrast_ratio("#000")).to be_between(4.5, 4.7)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "tokens.jsonc")
      File.write(path, '{"extends":"light","colors":{"background":"#fff","text":"#999"}}')
      out = StringIO.new
      expect(Auva::CLI.run([path, "--check"], out: out)).to eq(0)
      expect(out.string).to include("text / background: 2.85:1 FAIL (try text #757575)\n")
    end
  end

  it "draws the sheet title and labels" do
    width, _height, pixels = Zaniah::PNG.decode(Auva::Preview.render(Zaniah::Theme.dark, category: :spacing, width: 320, height: 90))
    title = (32...60).flat_map { |y| (32...200).map { |x| pixels.byteslice((y * width + x) * 4, 4) } }
    expect(title.uniq.length).to be > 1
  end

  it "labels every color with its name and value" do
    scene = Zaniah::Platform::Headless::Window.new(width: 800, height: 480)
    scene.text_system = Auva::Png.text_system
    scene.draw { Auva::Preview.element(Auva.builtin("dark"), category: :colors) }
    scene.tick
    texts = scene.text_runs.map { |run| run[2] }
    expect(texts).to include(*Zaniah::Theme::Colors.members.map(&:to_s), "#2563a8", "#00000099")
  end

  it "exports only the requested category" do
    directory = Dir.mktmpdir("auva")
    expect(Auva::CLI.run(["--builtin", "dark", "--category", "spacing", "--export", directory])).to eq(0)
    expect(Dir.children(directory)).to eq(["spacing.png"])
    expect(Auva::CLI.run(["--builtin", "dark", "--category", "nope"], err: StringIO.new)).to eq(1)
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  it "reports unusable arguments without a backtrace" do
    directory = Dir.mktmpdir("auva")
    file = File.join(directory, "file")
    File.write(file, "")
    [[], [directory], ["--themes", ","], ["--builtin", "dark", "--category", "colors", "--export", File.join(file, "sheets")]].each do |argv|
      err = StringIO.new
      expect(Auva::CLI.run(argv, out: StringIO.new, err: err)).to eq(1)
      expect(err.string).to start_with("auva: ")
    end
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  def wait_until
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    sleep 0.05 until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    expect(yield).to be_truthy
  end

  it "keeps watching by modification time when native watching is unavailable" do
    allow(Zaniah::Platform).to receive(:watch).and_raise(Zaniah::Error, "no watcher")
    directory = Dir.mktmpdir("auva")
    path = File.join(directory, "tokens.jsonc")
    File.write(path, '{"extends":"light"}')
    watcher = Auva::Watcher.new(path)
    File.write(path, '{"extends":"dark"}')
    File.utime(Time.now + 10, Time.now + 10, path)
    expect(watcher.poll).to be(true)
    expect(watcher.theme).to eq(Zaniah::Theme.dark)
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  it "repeats the check and reports errors while watching" do
    directory = Dir.mktmpdir("auva")
    path = File.join(directory, "tokens.jsonc")
    File.write(path, '{"extends":"light"}')
    out, err, status = StringIO.new, StringIO.new, nil
    thread = Thread.new { status = Auva::CLI.run([path, "--check", "--watch"], out: out, err: err) }
    wait_until { out.string.include?("watching") }
    File.write(path, "{")
    File.utime(Time.now + 10, Time.now + 10, path)
    wait_until { err.string.include?("Expected") }
    File.write(path, '{"extends":"light","colors":{"text":"#fff"}}')
    File.utime(Time.now + 20, Time.now + 20, path)
    wait_until { out.string.include?("text / background: 1.05:1 FAIL") }
    thread.raise(Interrupt)
    thread.join
    expect(status).to eq(0)
    expect(out.string).to end_with("auva: stopped\n")
  ensure
    thread&.kill&.join
    FileUtils.remove_entry(directory) if directory
  end

  it "writes deterministic category sheets" do
    directory = Dir.mktmpdir("auva")
    expect(Auva::CLI.run(["--builtin", "dark", "--export", File.join(directory, "nested")])).to eq(0)
    expect(Dir[File.join(directory, "nested", "*.png")].map { |path| File.basename(path) }).to include("colors.png", "typography.png", "buttons.png")
  ensure
    FileUtils.remove_entry(directory) if directory
  end

  it "reports malformed shadow members as token errors" do
    file = Tempfile.new(["tokens", ".jsonc"])
    file.write('{"shadows":{"sm":{"wat":"x"}}}')
    file.close
    expect { Auva.load(file.path) }.to raise_error(Auva::Error, /unknown token/)
  ensure
    file&.unlink
  end

  it "renders a named preview category" do
    expect(Auva::Preview.render(Zaniah::Theme.dark, category: :components).byteslice(0, 4)).to eq("\x89PNG".b)
    expect { Auva::Preview.render(Zaniah::Theme.dark, category: :unknown) }.to raise_error(Auva::Error)
  end

  it "builds a native preview element without requiring a window" do
    expect(Auva::Preview.element(Zaniah::Theme.dark, category: :components)).to be_a(Zaniah::Div)
    expect(Auva::Preview::COMPONENT_COUNT).to be >= 20
  end

  it "builds the full typography scale preview" do
    expect(Auva::Preview.element(Zaniah::Theme.dark, category: :typography)).to be_a(Zaniah::Div)
  end

  it "renders token categories from the active theme" do
    %i[spacing radii shadows motion buttons].each do |category|
      bytes = Auva::Preview.render(Zaniah::Theme.dark, category: category, width: 320, height: 240)
      expect(bytes.byteslice(0, 8)).to eq("\x89PNG\r\n\x1a\n".b)
      expect(bytes).to eq(Auva::Preview.render(Zaniah::Theme.dark, category: category, width: 320, height: 240))
    end
  end

  it "falls back when the native preview backend is unavailable" do
    output = StringIO.new
    allow(output).to receive(:tty?).and_return(true)
    allow(Auva::Preview).to receive(:show).and_raise(SystemCallError, "backend unavailable")
    expect(Auva::CLI.run(["--builtin", "dark"], out: output, err: StringIO.new)).to eq(0)
    expect(output.string).to include("loaded 1 theme")
  end

  it "draws text in the preview window" do
    shown = nil
    allow_any_instance_of(Zaniah::Platform::Headless::Window).to receive(:run) do |window|
      window.tick
      shown = window.text_runs.map { |run| run[2] }
      expect(window.text_system).to respond_to(:paint_line)
    end
    Auva::Preview.show(Zaniah::Theme.dark, category: :colors, backend: :headless)
    expect(shown).to include(a_string_including("colors"))
  end

  it "builds switchable theme tabs for the preview" do
    tabs = Auva::Preview.send(:build_theme_tabs, [["dark", Zaniah::Theme.dark], ["light", Zaniah::Theme.light]], :colors)
    expect(tabs).to be_a(Zaniah::UI::Tabs)
  end
end
