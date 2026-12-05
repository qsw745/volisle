/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.13',
  build: 95,
  date: '2026 年 11 月 30 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'November 30, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.13-universal.dmg',
  dmgSize: '13.4 MB',
  dmgSha256: 'b42aeb1adb0907ae0e2f081d853dda512d65ee3db0f28fba4ec0a83a96cefa51',
  source: '/downloads/Volisle-0.9.13-source.tar.gz',
  sourceSize: '20.5 MB',
  sourceSha256: '218b3a0e48fd49e27785a2d363b4a26593f218471c595f59b96812249951ed11',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
