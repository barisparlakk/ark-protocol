# ARK Protocol Web

ARK Protocol açılış sahnesi ve web arayüzü (Vite + React 18 + TypeScript + Three.js).

## Kurulum ve çalıştırma

Bu dizinden (`ark-protocol/apps/web`) aşağıdaki komutları çalıştırın:

```bash
pnpm install
pnpm dev
```

Üretim derlemesi (TypeScript tip denetimi + Vite build):

```bash
pnpm build
pnpm preview
```

## Sabit kare hata ayıklama (`?t=`)

URL'ye `?t=<saniye>` parametresi eklendiğinde sahne yalnızca belirtilen saniyedeki tek kareyi çizer, animasyon döngüsünü durdurur (`preserveDrawingBuffer: true`) ve hazır olduğunda `document.body.dataset.ready = "1"` değerini atar:

- `?t=8.5` — itiraz süresi (öneri açık, süre yayı görünür)
- `?t=12.9` — kesinleşme anı (yeni durum ve işlem özeti)
