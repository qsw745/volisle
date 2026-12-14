/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.18',
  build: 104,
  date: '2026 年 12 月 14 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 14, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.18-universal.dmg',
  dmgSize: '14.1 MB',
  dmgSha256: '90b260380cb6555f5d3e2286791d3b9830159fde5a540a18a464a52af2a41022',
  source: '/downloads/Volisle-0.9.18-source.tar.gz',
  sourceSize: '20.6 MB',
  sourceSha256: '36963bdbed084ced04b7dc1af59b1e037352bb54d27daafd50413c9046e3bbfc',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
