/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.26',
  build: 112,
  date: '2026 年 12 月 16 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 16, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.26-universal.dmg',
  dmgSize: '16.4 MB',
  dmgSha256: 'bd58acc94521c861fc807f927c165d64f5bddbca37cad6ef4ef5314508a5a8b3',
  source: '/downloads/Volisle-0.9.26-source.tar.gz',
  sourceSize: '20.8 MB',
  sourceSha256: '57e8b9aad6f3fa4d56c1253fec953a6b439fba8e05199975e71a3e5f4094b9f1',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
