/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.27',
  build: 113,
  date: '2026 年 12 月 17 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 17, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.27-universal.dmg',
  dmgSize: '16.5 MB',
  dmgSha256: '4810476c96563ecb076bc9b0c18beb43bd0b9fd14fd867e3d2d1fd21658c784f',
  source: '/downloads/Volisle-0.9.27-source.tar.gz',
  sourceSize: '20.8 MB',
  sourceSha256: '2c0e9806357e89d4d96af4972b5c355471636bfa4cac5c719f6d555dc829969d',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
