/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.24',
  build: 110,
  date: '2026 年 12 月 15 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 15, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.24-universal.dmg',
  dmgSize: '15.3 MB',
  dmgSha256: 'cd377b25b4a25ee30d5fde0a0020f81f2c032c771aac7ec0d7dbdde5122c6ea2',
  source: '/downloads/Volisle-0.9.24-source.tar.gz',
  sourceSize: '20.6 MB',
  sourceSha256: '16a9112705f33efd131fa905336d2c3c747ecb6304c83a794fbbb7d8512b62e3',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
