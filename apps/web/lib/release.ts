/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.21',
  build: 107,
  date: '2026 年 12 月 15 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 15, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.21-universal.dmg',
  dmgSize: '14.6 MB',
  dmgSha256: '3f497ad37014215230bd2f768813173aaf78fe2f23d7b121515c7bf61f37e1ea',
  source: '/downloads/Volisle-0.9.21-source.tar.gz',
  sourceSize: '20.6 MB',
  sourceSha256: '166ad4535b80ab5c2ce8b1577deec59449804577427531eb6f115ccbf4141a09',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
