import { EN } from './en';

const TR_TR = {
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
  story: {
    stepLabel(step: number, total: number): string {
      return `Adım ${step} / ${total}`;
    },
    step2: {
      title: 'Her izleyici gördüğünü imzalar.',
      body: 'Üç bağımsız izleyici aynı servisi ölçer. Her rapor EIP-712 ile imzalanır; kim, neyi, ne zaman gördü, zincirde doğrulanır.',
      rows: [
        { label: 'subjectId', value: 'production-api', labelMono: true, valueMono: false },
        { label: 'outcome', value: 'OFFLINE (Çevrimdışı)', labelMono: true, valueMono: false },
        { label: 'observedAt', value: '14:02:11', labelMono: true, valueMono: false },
        { label: 'validUntil', value: '14:07:11', labelMono: true, valueMono: false },
        { label: 'nonce', value: '41', labelMono: true, valueMono: false },
        { label: 'imza', value: '0x9f3c…a71e', labelMono: false, valueMono: true },
      ],
      note: 'Örnek veri. Gerçek imzalar demoda görünür.',
    },
    step3: {
      title: 'Politika tek kanıta değil, çoğunluğa bakar.',
      body: 'Her aktif kaynağın son kanıtı sayılır, ters düşenler de. Öneren, işine gelmeyen raporu dışarıda bırakamaz.',
      rows: [
        { label: 'En az katılımcı', value: '2' },
        { label: 'En az uyuşan', value: '2' },
        { label: 'Uzlaşma oranı', value: '%60' },
        { label: 'Bu turda', value: '3 rapor, 2 Çevrimdışı, 1 Sağlıklı' },
      ],
      note: 'Demo politikasının değerleri.',
    },
    step4: {
      title: 'Sonuç hemen yazılmaz, itiraza açılır.',
      body: 'Öneri açıldığında itiraz süresi başlar. Özne sahibi ya da aktif bir kaynak itiraz edebilir; kararı ayrı bir hakem verir. Hakemin de süresi sınırlıdır, özne süresiz donmaz.',
      remaining(seconds: number): string {
        return `İtiraz için kalan: ${seconds} sn`;
      },
      progressAriaLabel: 'İtiraz süresi ilerlemesi',
    },
    step5: {
      title: 'Süre dolunca durum zincirde kesinleşir.',
      body: 'Kesinleşen durum sürüm numarasıyla birlikte zincire yazılır. Başka sözleşmeler ve uygulamalar onu tek bir çağrıyla okur.',
      statusLabel: 'Durum',
      statusValue: 'Çevrimdışı (OFFLINE)',
      versionLabel: 'Sürüm',
      versionValue: '4 → 5',
      txLabel: 'İşlem',
      note: 'Örnek işlem. Demoda gerçek işlem hash\'i görünür.',
    },
  },
  testnet: {
    eyebrow: 'Monad Testnet · zincir 10143',
    title: 'Sözleşmeler zincirde canlı.',
    body: "ARK'ın dört sözleşmesi Monad Testnet'e kuruldu. Her adres gezginde açılır; kanıt, öneri ve kesinleşme olayları bu adreslerden okunur.",
    openExplorer: 'Gezginde aç ↗',
    copy: 'Kopyala',
    copied: 'Kopyalandı',
  },
} as const;

type Widen<T> = T extends string
  ? string
  : T extends number
    ? number
    : T extends boolean
      ? boolean
      : T extends (...args: infer A) => infer R
        ? (...args: A) => R
        : T extends readonly (infer U)[]
          ? readonly Widen<U>[]
          : { readonly [K in keyof T]: Widen<T[K]> };

export type Strings = Widen<typeof TR_TR>;
export type Lang = 'tr' | 'en';

function readLang(): Lang {
  try {
    const q = new URLSearchParams(window.location.search).get('lang');
    if (q === 'en' || q === 'tr') {
      window.localStorage.setItem('ark-lang', q);
      return q;
    }
    return window.localStorage.getItem('ark-lang') === 'en' ? 'en' : 'tr';
  } catch {
    return 'tr';
  }
}

export const LANG: Lang = readLang();
export const TR: Strings = LANG === 'en' ? EN : TR_TR;

export function setLang(lang: Lang): void {
  try {
    window.localStorage.setItem('ark-lang', lang);
  } catch {
    /* storage unavailable: the query string still carries the choice */
  }
  const url = new URL(window.location.href);
  url.searchParams.set('lang', lang);
  window.location.href = url.toString();
}

if (typeof document !== 'undefined') {
  document.documentElement.lang = LANG;
  document.title = TR.title;
}
