/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.17',
  build: 101,
  date: '2026 年 12 月 14 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 14, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.17-universal.dmg',
  dmgSize: '13.7 MB',
  dmgSha256: '4140b357c0c584740628c686216935be7f193343f7e30c999e736830266a7a85',
  source: '/downloads/Volisle-0.9.17-source.tar.gz',
  sourceSize: '20.6 MB',
  sourceSha256: '7fe8540c10f4f9a08cbdb40861e4e34db4b6db0ac71c2ad5cfd616ce21077ac6',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
