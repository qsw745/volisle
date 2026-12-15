/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.20',
  build: 106,
  date: '2026 年 12 月 15 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 15, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.20-universal.dmg',
  dmgSize: '14.3 MB',
  dmgSha256: 'b752fe0843821f019d587d15e3d57465ad960c85d48ef1a25b3fb0daeefffa42',
  source: '/downloads/Volisle-0.9.20-source.tar.gz',
  sourceSize: '20.6 MB',
  sourceSha256: 'eee1d1da2129a39dc58817b8591be33878623c162c94c509067062dabcc78204',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
