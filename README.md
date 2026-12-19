# ARK Protocol

**Kanıt, zincirde duruma dönüşür.**

ARK, Monad üzerinde kanıta dayalı bir durum protokolüdür. Bağımsız kaynaklar gördüklerini EIP-712 ile imzalar, bir politika bu raporları yeter sayıyla tartar, önerilen durum değişikliği bir itiraz penceresi açar ve pencere kapanınca yeni durum, herhangi bir sözleşmenin tek çağrıyla okuyabileceği bir sürüm numarasıyla zincirde kesinleşir. Token yok, tek bir oracle yok.

API sağlık izleme ("`production-api` ayakta mı, çöktü mü?") ilk demo kullanım alanıdır, protokolün sınırı değildir.

- Canlı site: https://ark-protocol.vercel.app
- Ağ: Monad Testnet (zincir kimliği 10143)

Tüm kod [`ark-protocol/`](./ark-protocol) klasöründedir; aşağıdaki yollar bu klasöre göredir.

## Monad Testnet'teki sözleşmeler

| Sözleşme | Adres |
|---|---|
| ArkHub | [`0xa852f00304C995Fe2C9a18Ce872FeAD8b9D1E9eB`](https://testnet.monadvision.com/address/0xa852f00304C995Fe2C9a18Ce872FeAD8b9D1E9eB) |
| ArkRegistry | [`0x44a270143B64936A5cd14624E0F3aE03cFc2d341`](https://testnet.monadvision.com/address/0x44a270143B64936A5cd14624E0F3aE03cFc2d341) |
| ArkEvidence | [`0xD2e8cc58ea45AF00966f814E8c8357695B246c7d`](https://testnet.monadvision.com/address/0xD2e8cc58ea45AF00966f814E8c8357695B246c7d) |
| ArkStateEngine | [`0x003fE8c8Ae2db8b51ABa00C392B6D120a9616bdC`](https://testnet.monadvision.com/address/0x003fE8c8Ae2db8b51ABa00C392B6D120a9616bdC) |

Demo şeması, politikası ve `production-api` öznesi (üç izleyici imzacısı ve ayrı bir hakem) bu sözleşmelere kayıtlıdır. Zincirdeki bytecode, dondurulmuş ABI v1 derlemesidir; bu repodaki 3. tur güvenlik düzeltmeleri (ABI aynı) henüz yeniden kurulmadı.

## Nasıl çalışır

1. **Kanıt.** Her kaynak `Evidence(subjectId, sourceId, evidenceHash, outcome, observedAt, validUntil, nonce)` yapısını EIP-712 ile imzalar (domain `ARK Protocol`, sürüm `1`, doğrulayan sözleşme `ArkEvidence`). İmzayı herkes zincire iletebilir; sözleşme imzacının o özne için yetkili bir kaynak olduğunu kontrol eder.
2. **Politika.** `ArkStateEngine.proposeTransition`, her aktif kaynağın son geçerli kanıtını (ters düşenler dahil) politikaya göre toplar: en az katılımcı, en az uyuşan kaynak, uzlaşma oranı ve katılım payı. Yeter sayıya ulaşmayan öneri geri çevrilir.
3. **İtiraz.** Öneri bir itiraz penceresi açar. Özne sahibi ya da aktif bir kaynak itiraz edebilir; politikada belirlenen hakem (kendisi asla itiraz edemez) sınırlı bir süre içinde itirazı kabul eder ya da reddeder, böylece özne süresiz donmaz.
4. **Kesinleşme.** Pencere kapanınca `finalize` kanıtları yeniden kontrol eder ve yeni durumu artan sürüm numarasıyla yazar. Diğer sözleşmeler durumu `ArkStateEngine.getState` ile okur.

## Repo yapısı

| Yol | İçerik |
|---|---|
| `src/` | Solidity sözleşmeleri (`ArkHub`, `ArkRegistry`, `ArkEvidence`, `ArkStateEngine`) |
| `test/` | Foundry birim, fuzz, invariant ve gas testleri (157 test geçiyor) |
| `security/` | Üç iç güvenlik inceleme turu, PoC ve regresyon testleri |
| `abi/` | Dondurulmuş ABI v1 JSON dosyaları |
| `sdk/` | `@ark-protocol/sdk` (TypeScript, viem): okuma, yazma, EIP-712 imzalama, hata çözümleme, yalnızca loglardan zaman çizelgesi |
| `examples/` | Yerel Anvil üzerinde uçtan uca API sağlık örneği |
| `script/` | Foundry kurulum ve demo script'leri |
| `apps/web/` | Tanıtım sitesi (Vite, React, three.js), Türkçe arayüz |
| `docs/` | Arayüzler, depolama düzeni, tehdit modeli, kurulum |

## Çalıştırma

Gerekenler: Foundry, Node.js 20+, pnpm.

```bash
# sözleşmeler
cd ark-protocol
forge build
forge test --summary

# SDK + yerel uçtan uca demo (kendi Anvil'ini açar ve kapatır)
pnpm install
pnpm -r build
pnpm -r test
pnpm --filter examples start

# web sitesi
cd apps/web && pnpm install && pnpm dev
```

## Durum ve sınırlar

- Yalnızca testnet, denetlenmedi. `security/` altındaki incelemeler iç incelemelerdir.
- Demodaki izleyici raporları simülasyondur; imza doğrulama, öneri ve kesinleşme gerçek sözleşme çağrılarıdır.
- Ham kanıt verisi zincir dışında tutulur; zincire yalnızca özeti (hash) yazılır.
- v1'de şema ve politika kaydı sahibin kontrolündedir.
- Özel anahtarları ya da `.env` dosyalarını asla commit etmeyin.
