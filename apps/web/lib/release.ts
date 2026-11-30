/** The one place that says whether a public build exists. Flip `published`
 * only together with a notarized, verified package and its update entry. */
export const release = {
  version: '0.9.12',
  build: 94,
  date: '2026 年 11 月 17 日',
  /** English date for /en/ pages; update together with `date`. */
  dateEn: 'November 17, 2026',
  published: true,
  /** Paths below the site base; must match the uploaded files byte for byte. */
  dmg: '/downloads/Volisle-0.9.12-universal.dmg',
  dmgSize: '13.4 MB',
  dmgSha256: 'b7b4c67ddf6d5b3db39dc80323aff943e3a09e6579519f567836cb5d7a504c3c',
  source: '/downloads/Volisle-0.9.12-source.tar.gz',
  sourceSize: '20.5 MB',
  sourceSha256: 'ef3c98f5b84b48d480906f21269a0803358eda36ffb08d7f06705007995c8b7e',
  minimumSystem: 'macOS 15.4',
  verifiedSystem: 'Apple 芯片 Mac · macOS 27.2',
  /** Publisher name and contact; must be confirmed by the owner before publishing. */
  publisher: '个人开发者' as string,
  contact: '' as string,
};
