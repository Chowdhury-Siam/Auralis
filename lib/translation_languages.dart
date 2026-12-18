/// Direction picker catalog. Regional codes are kept for translation targets.
enum TranslationLanguage {
  automatic('auto', 'Any language'),
  english('en', 'English'),
  acehnese('ace', 'Acehnese'),
  afrikaans('af', 'Afrikaans'),
  albanian('sq', 'Albanian'),
  arabic('ar', 'Arabic'),
  aragonese('an', 'Aragonese'),
  armenian('hy', 'Armenian'),
  assamese('as', 'Assamese'),
  aymara('ay', 'Aymara'),
  azerbaijani('az', 'Azerbaijani'),
  bashkir('ba', 'Bashkir'),
  basque('eu', 'Basque'),
  belarusian('be', 'Belarusian'),
  bengali('bn', 'Bengali'),
  bhojpuri('bho', 'Bhojpuri'),
  bosnian('bs', 'Bosnian'),
  breton('br', 'Breton'),
  bulgarian('bg', 'Bulgarian'),
  burmese('my', 'Burmese'),
  cantonese('yue', 'Cantonese'),
  catalan('ca', 'Catalan'),
  cebuano('ceb', 'Cebuano'),
  simplifiedChinese(
    'zh-hans',
    'Chinese (simplified)',
    google: 'zh-CN',
    source: 'ZH',
  ),
  traditionalChinese(
    'zh-hant',
    'Chinese (traditional)',
    google: 'zh-TW',
    source: 'ZH',
  ),
  croatian('hr', 'Croatian'),
  czech('cs', 'Czech'),
  danish('da', 'Danish'),
  dari('prs', 'Dari'),
  dutch('nl', 'Dutch'),
  americanEnglish('en-us', 'English (American)', google: 'en', source: 'EN'),
  britishEnglish('en-gb', 'English (British)', source: 'EN'),
  esperanto('eo', 'Esperanto'),
  estonian('et', 'Estonian'),
  finnish('fi', 'Finnish'),
  french('fr', 'French'),
  canadianFrench('fr-ca', 'French (Canadian)', source: 'FR'),
  galician('gl', 'Galician'),
  georgian('ka', 'Georgian'),
  german('de', 'German'),
  swissGerman('de-ch', 'German (Switzerland)', source: 'DE'),
  greek('el', 'Greek'),
  guarani('gn', 'Guarani'),
  gujarati('gu', 'Gujarati'),
  haitianCreole('ht', 'Haitian Creole'),
  hausa('ha', 'Hausa'),
  hebrew('he', 'Hebrew'),
  hindi('hi', 'Hindi'),
  hungarian('hu', 'Hungarian'),
  icelandic('is', 'Icelandic'),
  igbo('ig', 'Igbo'),
  indonesian('id', 'Indonesian'),
  irish('ga', 'Irish'),
  italian('it', 'Italian'),
  japanese('ja', 'Japanese'),
  javanese('jv', 'Javanese'),
  kapampangan('pam', 'Kapampangan'),
  kazakh('kk', 'Kazakh'),
  konkani('gom', 'Konkani'),
  korean('ko', 'Korean'),
  kurmanji('kmr', 'Kurdish (Kurmanji)', google: 'ku'),
  sorani('ckb', 'Kurdish (Sorani)'),
  kyrgyz('ky', 'Kyrgyz'),
  latin('la', 'Latin'),
  latvian('lv', 'Latvian'),
  lingala('ln', 'Lingala'),
  lithuanian('lt', 'Lithuanian'),
  lombard('lmo', 'Lombard'),
  luxembourgish('lb', 'Luxembourgish'),
  macedonian('mk', 'Macedonian'),
  maithili('mai', 'Maithili'),
  malagasy('mg', 'Malagasy'),
  malay('ms', 'Malay'),
  malayalam('ml', 'Malayalam'),
  maltese('mt', 'Maltese'),
  maori('mi', 'Maori'),
  marathi('mr', 'Marathi'),
  mongolian('mn', 'Mongolian'),
  nepali('ne', 'Nepali'),
  norwegian('nb', 'Norwegian (bokmål)', google: 'no'),
  occitan('oc', 'Occitan'),
  oromo('om', 'Oromo'),
  pangasinan('pag', 'Pangasinan'),
  pashto('ps', 'Pashto'),
  persian('fa', 'Persian'),
  polish('pl', 'Polish'),
  portuguese('pt-pt', 'Portuguese', source: 'PT'),
  brazilianPortuguese('pt-br', 'Portuguese (Brazilian)', source: 'PT'),
  punjabi('pa', 'Punjabi'),
  quechua('qu', 'Quechua'),
  romanian('ro', 'Romanian'),
  russian('ru', 'Russian'),
  sanskrit('sa', 'Sanskrit'),
  serbian('sr', 'Serbian'),
  sesotho('st', 'Sesotho'),
  sicilian('scn', 'Sicilian'),
  slovak('sk', 'Slovak'),
  slovenian('sl', 'Slovenian'),
  spanish('es', 'Spanish'),
  latinAmericanSpanish('es-419', 'Spanish (Latin American)', source: 'ES'),
  sundanese('su', 'Sundanese'),
  swahili('sw', 'Swahili'),
  swedish('sv', 'Swedish'),
  tagalog('tl', 'Tagalog'),
  tajik('tg', 'Tajik'),
  tamil('ta', 'Tamil'),
  tatar('tt', 'Tatar'),
  telugu('te', 'Telugu'),
  tsonga('ts', 'Tsonga'),
  tswana('tn', 'Tswana'),
  turkish('tr', 'Turkish'),
  turkmen('tk', 'Turkmen'),
  ukrainian('uk', 'Ukrainian'),
  urdu('ur', 'Urdu'),
  uzbek('uz', 'Uzbek'),
  vietnamese('vi', 'Vietnamese'),
  welsh('cy', 'Welsh'),
  wolof('wo', 'Wolof'),
  xhosa('xh', 'Xhosa'),
  yiddish('yi', 'Yiddish'),
  zulu('zu', 'Zulu');

  const TranslationLanguage(
    this.code,
    this.label, {
    this._google,
    this._source,
  });

  final String code, label;
  final String? _google, _source;

  String get googleCode => _google ?? code;
  String get googleSource => _google ?? deepLSource.toLowerCase();
  String get deepLTarget => code.toUpperCase();
  String get deepLSource => _source ?? deepLTarget;
  bool get isEnglish => deepLSource == 'EN';

  static final _byCode = {
    for (final language in values) language.code: language,
  };
}

class TranslationDirection {
  const TranslationDirection._(this.from, this.to);

  // Keep persisted names and legacy translation cache keys intact.
  static const japaneseEnglish = TranslationDirection._(
    TranslationLanguage.automatic,
    TranslationLanguage.americanEnglish,
  );
  static const englishJapanese = TranslationDirection._(
    TranslationLanguage.english,
    TranslationLanguage.japanese,
  );

  final TranslationLanguage from, to;

  static bool canTranslate(TranslationLanguage from, TranslationLanguage to) =>
      to != TranslationLanguage.automatic &&
      to != TranslationLanguage.english &&
      from.deepLSource != to.deepLSource;

  static TranslationDirection? between(
    TranslationLanguage from,
    TranslationLanguage to,
  ) => canTranslate(from, to) ? TranslationDirection._(from, to) : null;

  static TranslationDirection? fromName(Object? name) {
    if (name == 'japaneseEnglish') return japaneseEnglish;
    if (name == 'englishJapanese') return englishJapanese;
    if (name is! String || name.length > 20) return null;
    final parts = name.split(':');
    if (parts.length != 2) return null;
    final from = TranslationLanguage._byCode[parts.first];
    final to = TranslationLanguage._byCode[parts.last];
    return from == null || to == null ? null : between(from, to);
  }

  String get name {
    if (this == japaneseEnglish) return 'japaneseEnglish';
    if (this == englishJapanese) return 'englishJapanese';
    return '${from.code}:${to.code}';
  }

  String get label => this == japaneseEnglish
      ? 'Any language → English'
      : '${from.label} → ${to.label}';

  String get source => from.code;
  String get target => this == japaneseEnglish ? 'en' : to.code;
  bool get isAutomatic => from == TranslationLanguage.automatic;

  @override
  bool operator ==(Object other) =>
      other is TranslationDirection && from == other.from && to == other.to;

  @override
  int get hashCode => Object.hash(from, to);
}
