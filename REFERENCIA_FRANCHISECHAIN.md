# FranchiseChain — Referencia de Datums y Redeemers

## Guía rápida de tipos en JSON de Cardano

```
Integer    →  { "int": 42 }
ByteString →  { "bytes": "hex_string" }  (sin 0x)
Bool True  →  { "constructor": 0, "fields": [] }   ← Plutus: True = index 0
Bool False →  { "constructor": 1, "fields": [] }   ← Plutus: False = index 1
List vacía →  { "list": [] }
```

---

## Convenciones de Precios en FranchiseChain

Para evitar decimales on-chain, **todos los precios van multiplicados × 100** (centavos):

| Valor real | En el datum | Campo |
|------------|-------------|-------|
| $150k USD/mes | `15_000_000` | `fdLastSalesUsdCents`, `dbTotalSalesUsdCents` |
| $22.50 ARS/USD | `2250` | `fdPriceArsUsdCents`, `dbArsUsdCents` |
| $5,000 ARS/token | `500_000` | `fmdOraclePriceCents`, `toPricePerTokenCents` |
| 85% satisfacción | `8500` | `ffsPriceCents` (feed satisfacción) |
| 50% COGS | `5000` | `fdCostOfGoodsSoldPct`, `dbCostOfGoodsSoldPct` |

---

## 01 — FranchiseToken Init

```json
{
  "constructor": 0,    ← FranchiseDatum (único constructor)
  "fields": [
    { "bytes": "<SYSTEM_ID_HEX>" },          // fdSystemId
    { "bytes": "<FRANCHISE_NAME_HEX>" },     // fdFranchiseName
    { "bytes": "<COUNTRIES_HEX>" },          // fdCountries (AR,BR,MX,CO)
    { "int": 50 },                           // fdTotalFranchiseCount
    { "int": 10 },                           // fdTokenizedFranchises
    { "int": 15_000_000 },                   // fdAverageRevenueUsdMo ($150k USD)
    { "int": 0 },                            // fdTotalTokenSupply (crece)
    { "int": 0 },                            // fdTokensReserved
    { "int": 40 },                           // fdEquityRepresentation (40%)
    { "int": 15_000_000 },                   // fdLastSalesUsdCents
    { "int": 5000 },                         // fdCostOfGoodsSoldPct (50%)
    { "int": 2250 },                         // fdPriceArsUsdCents ($22.50)
    { "int": 1742000000000 },               // fdLastSalesUpdateMs
    { "int": 1742000000000 },               // fdLastPythUpdateMs
    { "int": 1742000000000 },               // fdLastDividendMs
    { "bytes": "<OWNER_PKH>" },             // fdOwner
    { "bytes": "<RELAYER_PKH>" },           // fdOracleRelayer
    { "constructor": 1, "fields": [] }      // fdPaused = False
  ]
}
```

**Strings importantes codificados en hex:**
```bash
# BURGER-KING-LATAM-001
echo -n "BURGER-KING-LATAM-001" | xxd -p
# → 4255524745522d4b494e472d4c4154414d2d303031

# Burger King LATAM
echo -n "Burger King LATAM" | xxd -p
# → 4275726765722046696e2f4c41544146

# AR,BR,MX,CO
echo -n "AR,BR,MX,CO" | xxd -p
# → 41522c42522c4d582c434f
```

---

## 02 — FranchiseOracle Init

```
PythFranchiseFeedId constructors:
  FeedArsUsd                     → constructor: 0
  FeedAverageSalesPerFranchise   → constructor: 1
  FeedCommodityPrice             → constructor: 2
  FeedCustomerSatisfaction       → constructor: 3
```

**Campos del FranchiseFeedState:**
```
[ffsId, ffsPriceCents, ffsConfidencePPM, ffsPublishTimeMs, ffsOnChainTimeMs, ffsExponent]
```

**Ejemplo: ventas $150k USD/mes con 0.5% confianza:**
```json
{ "constructor": 0, "fields": [
    { "constructor": 1, "fields": [] },      // FeedAverageSalesPerFranchise
    { "int": 15_000_000 },                   // $150k USD x100
    { "int": 5000 },                         // 0.5% = 5000 PPM
    { "int": 1742000000000 },               // timestamp ms
    { "int": 1742000000000 },
    { "int": -2 }
]}
```

---

## 03 — FranchiseDividendDistributor Init

```
BatchStatus constructors:
  BatchOpen    → constructor: 0
  BatchPending → constructor: 1
  BatchPaid    → constructor: 2
```

**DividendBatch al inicio (todos ceros, estado Open):**
```json
{ "constructor": 0, "fields": [
    { "int": 202603 },                      // batchId (aaaamm)
    { "int": 1741900000000 },              // periodStart
    { "int": 0 },                           // periodEnd (se llena al cerrar)
    { "int": 0 },                           // totalSalesUsdCents
    { "int": 5000 },                        // cogsPercent
    { "int": 0 },                           // arsUsdCents
    { "int": 0 },                           // grossSavingsCents
    { "int": 0 },                           // netSavingsCents
    { "int": 0 },                           // divPerTokenCents
    { "int": 1_000_000 },                   // totalTokenSupply
    { "constructor": 1, "fields": [] },    // pythValidated = False
    { "constructor": 0, "fields": [] },    // status = BatchOpen
    { "int": 0 }                            // claimedCount
]}
```

---

## 04 — FranchiseSecondaryMarket Init

```
OrderStatus constructors:
  OrderActive    → constructor: 0
  OrderFilled    → constructor: 1
  OrderCancelled → constructor: 2
  OrderExpired   → constructor: 3
```

Precio inicial del oracle = `500_000` ($5,000 ARS/token × 100).
Rango válido de órdenes: `250_000` – `750_000` (±50%).

---

## Redeemers (acciones)

### FranchiseToken

| Redeemer | Constructor | Campos |
|----------|------------|--------|
| `IssueTokens` | 0 | amount (int), recipient (bytes) |
| `BurnTokens` | 1 | amount (int) |
| `UpdatePerformance` | 2 | salesUsd (int), cogsPercent (int), timestamp (int) |
| `UpdatePythPrices` | 3 | arsUsd (int), timestamp (int) |
| `SetPaused` | 4 | paused (bool constructor) |
| `UpdateRelayer` | 5 | newRelayer (bytes) |

### FranchiseOracle

| Redeemer | Constructor | Campos |
|----------|------------|--------|
| `UpdateFeeds` | 0 | Maybe FeedArsUsd, Maybe FeedSales, Maybe FeedCommodity, Maybe FeedSatisfaction |
| `ChangeRelayer` | 1 | newRelayer (bytes) |
| `PauseOracle` | 2 | paused (bool constructor) |

### FranchiseDividendDistributor

| Redeemer | Constructor | Campos |
|----------|------------|--------|
| `RecordPerformance` | 0 | salesUsd (int), cogsPercent (int), timestamp (int) |
| `ClosePeriod` | 1 | arsUsdRate (int), pythTimestamp (int) |
| `ClaimDividend` | 2 | holder (bytes), tokenAmount (int), batchId (int) |
| `OpenNewPeriod` | 3 | newBatchId (int) |

### FranchiseSecondaryMarket

| Redeemer | Constructor | Campos |
|----------|------------|--------|
| `PlaceSellOrder` | 0 | TokenOrder completo |
| `FillOrder` | 1 | orderId (int), buyer (bytes), amountBought (int) |
| `CancelOrder` | 2 | orderId (int), seller (bytes) |
| `UpdateOraclePrice` | 3 | priceCents (int), timestamp (int) |
| `SetMarketActive` | 4 | active (bool constructor) |

---

## Flujo completo en un mes

```
DÍA 1:   setup_preprod.sh → deploy 4 contratos on-chain
DÍA 1:   IssueTokens × 10 inversores → 1,000,000 tokens distribuidos
DÍA 1-28: RecordPerformance (diario) → acumula ventas USD
DÍA 29:  UpdatePythPrices → precios frescos de Pyth
DÍA 30:  ClosePeriod → batch pasa a Pending, dividendos calculados
DÍA 30:  ClaimDividend × 10 inversores → cada uno cobra su ARS
DÍA 31:  OpenNewPeriod(202604) → ciclo de abril comienza
```

---

## Diferencias Clave: SolarChain vs FranchiseChain

| Aspecto | SolarChain | FranchiseChain |
|--------|-----------|-----------------|
| **Unidad base** | kWh generados | USD ventas |
| **Cálculo dividendo** | kWh × precio_elec × 90% | sales × (1-cogs%) × 40% |
| **Feeds Pyth** | Electricidad, ARS/USD | Sales USD, Commodities, Satisfacción |
| **Período** | Mensual | Mensual |
| **ROI** | 7 meses | 48 meses (4 años) |
| **Mercado** | 50k edificios | 170k franquicias |

---

## Timestamps útiles

```bash
# Timestamp actual en ms
date +%s%3N

# 2026-03-01 00:00:00 UTC en ms
date -d "2026-03-01" +%s%3N   # Linux
date -j -f "%Y-%m-%d" "2026-03-01" +%s%3N  # macOS
# → 1741900000000 aprox

# 7 días en ms
echo $((7 * 24 * 60 * 60 * 1000))
# → 604800000

# 30 días en ms
echo $((30 * 24 * 60 * 60 * 1000))
# → 2592000000
```

---

## Codificar strings a hex

```bash
# Sistema ID
echo -n "BURGER-KING-LATAM-001" | xxd -p
# 4255524745522d4b494e472d4c4154414d2d303031

# Nombre franquicia
echo -n "Burger King LATAM" | xxd -p
# 4275726765722046696e2f4c41544146

# Países
echo -n "AR,BR,MX,CO" | xxd -p
# 41522c42522c4d582c434f
```

---

## Obtener PubKeyHash de una address

```bash
cardano-cli address key-hash \
  --payment-verification-key-file keys/inversor_1/payment.vkey
```

---

## Validaciones importantes

### FranchiseToken
- `UpdatePerformance`: POS data < 1 hora de antigüedad
- `UpdatePythPrices`: Pyth data < 2 minutos de antigüedad
- Supply máximo: 1,000,000 tokens
- COGS debe estar entre 0-100%
- ARS/USD debe estar entre $5-$5000

### FranchiseOracle
- Feeds Pyth < 1 hora de antigüedad (para sales)
- Feeds Pyth < 2 minutos de antigüedad (para ARS/USD)
- Confianza < 1% (< 10,000 PPM)
- Sales razonable: $50k-$500k USD/mes

### FranchiseDividendDistributor
- RecordPerformance: solo en estado BatchOpen
- ClosePeriod: requiere feeds Pyth frescos
- ClaimDividend: batch debe estar en BatchPending
- OpenNewPeriod: batch anterior debe estar BatchPaid

### FranchiseSecondaryMarket
- Precio de orden debe estar ±50% del oracle
- Órdenes máximas: 50 simultáneas
- Validez máxima de orden: 30 días
- Fee protocolo: 2%

---

*Documento actualizado: Marzo 2026*
*Buildathon Cardano + Pyth Network — Buenos Aires*
