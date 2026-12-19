export const TR = {
  title: 'ARK, kanıt duruma dönüşür',
  nav: {
    ariaLabel: 'Ana menü',
    brand: 'ARK',
    links: [
      { href: '#nasil', label: 'Nasıl çalışır' },
      { href: '#kanit', label: 'Kanıtlar' },
      { href: '#gelistirici', label: 'Geliştiriciler' },
    ],
    cta: {
      href: '#demo',
      label: 'Demoyu aç',
    },
  },
  watchers: {
    prefix: 'İzleyici ',
    codes: ['A', 'B', 'C'] as const,
    waiting: 'bekliyor',
  },
  outcomes: {
    ok: 'Sağlıklı',
    off: 'Çevrimdışı',
  },
  state: {
    subject: 'production-api',
    initialVersion: 4,
    meta(version: number, txShort?: string): string {
      return `production-api, sürüm ${version}` + (txShort ? `, işlem ${txShort}` : '');
    },
    phaseProposal(outcomeLabel: string, seconds: number): string {
      return `Öneri: ${outcomeLabel}, itiraz için ${seconds} sn`;
    },
    phaseFinalized: 'Zincirde kesinleşti',
    phaseQuorum(matched: number, required: number): string {
      return `Yeter sayı ${matched} / ${required}`;
    },
  },
  hero: {
    headingLine1: 'Kanıt, zincirde',
    headingLine2: 'duruma dönüşür.',
    body: 'Bağımsız izleyicilerin imzalı raporları politikanın yeter sayısıyla tartılır. İtiraz süresi dolunca sonuç zincirde kesinleşir.',
    primaryAction: 'Canlı demoyu çalıştır',
    secondaryAction: {
      href: '#nasil',
      label: 'Nasıl çalışır',
    },
    simulationNote:
      'İzleyici raporları simülasyon. İmza doğrulama, öneri ve kesinleşme gerçek işlem. Süreler hızlandırılmış.',
  },
} as const;
