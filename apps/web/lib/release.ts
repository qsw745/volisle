/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.16',
  build: 100,
  date: '2026 年 12 月 14 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'December 14, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.16-universal.dmg',
  dmgSize: '13.6 MB',
  dmgSha256: 'de1a0e9f051d3a873a18b25ccc5894e56e8c7bc284b8306ecd497b8b0f905f60',
  source: '/downloads/Volisle-0.9.16-source.tar.gz',
  sourceSize: '20.5 MB',
  sourceSha256: 'f3fb8cd6d655069575642caa8d0e1be5f33c6c7bb2bebbac3c38dd222b273096',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
