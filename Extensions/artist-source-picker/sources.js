// Compatibility extension for installations with open_url and targetNAI.
function analyze(input) {
  const target = input.targetNAI || {};
  const builtIn = Array.isArray(target.sources) ? target.sources : [];
  if (builtIn.some(site => site.id === 'grimoire')) {
    return '当前版本已内置画师来源目录，可按现有 sources 的底模范围和用途挑选。';
  }
  const model = String(target.id || '');
  const version = model === 'nai-diffusion-5-full' ? 'V5'
    : model.startsWith('nai-diffusion-4-5-') ? 'V4.5'
    : model.startsWith('nai-diffusion-4-') ? 'V4' : '';
  const sites = [
    {name:'社区 V4.5 画师串', scope:'V4.5，按具体分册核对 Full 或 Curated', use:'带权重配方', versions:['V4.5'],
      url:'https://github.com/2332239652/novelai-assistant/blob/master/artist-strings.md'},
    {name:'NAI Grimoire 施法全书', scope:'组合表未标底模', use:'画师组合和原始比例，别名可到画师列表核对', versions:[],
      url:'https://github.com/renchonghan/NAI-Grimoire#画风组合速查--verified-art-style-combos'},
    {name:'SeSe 画风指南', scope:'V5 / V4.5 指南，逐例核对', use:'画师混合示例与写法', versions:['V5','V4.5'],
      url:'https://sese2000ai.com/novelai-v45-art-style-guide/'},
    {name:'MySpellStorage 画风合成', scope:'V4 与 V3 分节', use:'双画师和不同混合比例的样图', versions:['V4','V3'],
      url:'https://myspellstorage.com/【novelai-v3】アーティスト名による絵柄の影響【絵柄/'},
    {name:'Pingu 融合画风图鉴', scope:'V3', use:'多画师配方与样图', versions:['V3'],
      url:'https://nai-bot.pages.dev/法典/artists-gallery/'}
  ];
  const referenceFirst = /样图|对照|对比|reference|compare/i.test(String(input.goal || ''));
  const score = site => {
    const fit = !site.versions.length ? 1 : site.versions.includes(version) ? 0 : 2;
    const relevant = referenceFirst ? site.use.includes('样图') : /配方|比例/.test(site.use);
    return fit * 2 + (relevant ? 0 : 1);
  };
  const addresses = new Set(builtIn.map(site => site.url));
  const choices = sites.filter(site => !addresses.has(site.url)).sort((a,b) => score(a)-score(b));
  return [
    '当前生图底模 ' + (target.label || model || '待确认') + (model ? '（' + model + '）' : '') + '。',
    '优先用户的首选法典和同底模配方。需要其他来源时，从下列网址选一项调用 open_url；看过页面后用 save_artist 保存实际画师。画面足够时直接组装，无需逐站查询。跨版本样图只作参考，在配方中写明原底模。保留原串的逐位权重，样图相似度或参考强度不能当画师权重。',
    ...choices.map(site => site.name + ' | ' + site.scope + ' | ' + site.use + ' | ' + site.url)
  ].join('\n');
}
