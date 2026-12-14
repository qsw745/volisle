/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.14',
  build: 96,
  date: '2026 年 12 月 5 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 5, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.14-universal.dmg',
  dmgSize: '13.5 MB',
  dmgSha256: '5e342bc5fc27812b6a2e6d6d9877cd7ad62344a171c32121aed23a426a3942a1',
  source: '/downloads/Volisle-0.9.14-source.tar.gz',
  sourceSize: '20.5 MB',
  sourceSha256: '4c0138fa5789cc224ffb3a8fbff37b61b6cb177eb6e780fda853abca543d69ef',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
