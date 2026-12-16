/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.25',
  build: 111,
  date: '2026 年 12 月 16 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 16, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.25-universal.dmg',
  dmgSize: '16.3 MB',
  dmgSha256: '7a71592fbf3c25b9c2c717101e4fadc482359a9ace2b546ea816831b67550e31',
  source: '/downloads/Volisle-0.9.25-source.tar.gz',
  sourceSize: '20.8 MB',
  sourceSha256: '083060684e082ece449725f47634efac78fbec8d29d5f95dade816dbfa02c052',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
