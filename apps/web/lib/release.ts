/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.23',
  build: 109,
  date: '2026 年 12 月 15 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 15, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.23-universal.dmg',
  dmgSize: '14.9 MB',
  dmgSha256: '70d81b9d9ef78b7fb42dce15a6bb8b818f99ad1dfea1b73ab9a4fcf3168cc88d',
  source: '/downloads/Volisle-0.9.23-source.tar.gz',
  sourceSize: '20.6 MB',
  sourceSha256: 'b2f07dc9f73ebf97fc9c5bda749a77ae805563933d9844ad6c6e8306ceb961b3',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
