{-# LANGUAGE DataKinds             #-}
{-# LANGUAGE DeriveAnyClass        #-}
{-# LANGUAGE DeriveGeneric         #-}
{-# LANGUAGE FlexibleContexts      #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE NoImplicitPrelude     #-}
{-# LANGUAGE OverloadedStrings     #-}
{-# LANGUAGE ScopedTypeVariables   #-}
{-# LANGUAGE TemplateHaskell       #-}
{-# LANGUAGE TypeApplications      #-}
{-# LANGUAGE TypeFamilies          #-}
{-# LANGUAGE TypeOperators         #-}

-- | FranchiseDividendDistributor: Contrato de distribución automática de dividendos.
--   Ciclo mensual: BatchOpen → RecordPerformance → ClosePeriod → ClaimDividend → OpenNewPeriod
--   Adaptado de DividendDistributor.hs para franquicias.
--   Buildathon Cardano + Pyth Network — Buenos Aires, Marzo 2026.

module FranchiseDividendDistributor
  ( DividendBatch (..)
  , BatchStatus (..)
  , FranchiseDividendDatum (..)
  , FranchiseDividendRedeemer (..)
  , typedValidator
  , validator
  , validatorHash
  , validatorAddress
  ) where

import           Data.Aeson           (FromJSON, ToJSON)
import           GHC.Generics         (Generic)
import           Ledger               hiding (singleton)
import           Ledger.Ada           as Ada
import qualified Ledger.Typed.Scripts as Scripts
import           Ledger.Value         as Value
import qualified PlutusTx
import           PlutusTx.Prelude     hiding (Semigroup (..), unless)
import           Prelude              (Show)

-- ---------------------------------------------------------------------------
-- TIPOS DE DATOS
-- ---------------------------------------------------------------------------

-- | Estado de un batch de distribución de dividendos.
data DividendBatch = DividendBatch
  { dbBatchId                :: Integer        -- ^ ID del batch (ej: 202603 = Marzo 2026)
  , dbPeriodStartMs          :: POSIXTime      -- ^ Inicio del período
  , dbPeriodEndMs            :: POSIXTime      -- ^ Fin del período
  , dbTotalSalesUsdCents     :: Integer        -- ^ Total de ventas en USD centavos
  , dbCostOfGoodsSoldPct     :: Integer        -- ^ COGS como % (5000 = 50%)
  , dbArsUsdCents            :: Integer        -- ^ Tipo de cambio ARS/USD × 100
  , dbGrossSavingsCents      :: Integer        -- ^ Ahorros brutos en ARS centavos
  , dbNetSavingsCents        :: Integer        -- ^ Ahorros netos (90%) en ARS centavos
  , dbDivPerTokenCents       :: Integer        -- ^ Dividendo por token en ARS centavos
  , dbTotalTokenSupply       :: Integer        -- ^ Supply total al momento del cierre
  , dbPythValidated          :: Bool           -- ^ ¿Validado con feeds Pyth frescos?
  , dbStatus                 :: BatchStatus    -- ^ Estado actual del batch
  , dbClaimedCount           :: Integer        -- ^ Cuántos holders han cobrado
  } deriving stock    (Show, Generic)
    deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''DividendBatch [('DividendBatch, 0)]
PlutusTx.makeLift ''DividendBatch

-- | Estados posibles de un batch.
data BatchStatus
  = BatchOpen                 -- ^ Abierto, acumulando datos
  | BatchPending              -- ^ Cerrado, pendiente que holders curen
  | BatchPaid                 -- ^ Todos los dividendos pagados
  deriving stock    (Show, Generic, Eq)
  deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''BatchStatus
  [ ('BatchOpen,    0)
  , ('BatchPending, 1)
  , ('BatchPaid,    2)
  ]
PlutusTx.makeLift ''BatchStatus

-- | Datum principal del distribuidor de dividendos.
data FranchiseDividendDatum = FranchiseDividendDatum
  { -- Identificación
    fddSystemId              :: BuiltinByteString
    -- ^ ID del sistema de franquicias
  , fddCurrentBatch          :: DividendBatch
    -- ^ Batch actual en procesamiento
  , fddHistoryCount          :: Integer
    -- ^ Cantidad de batches históricos cerrados
  , fddTotalDistributed      :: Integer
    -- ^ Total acumulado distribuido (ARS centavos)
    
    -- Administración
  , fddOwner                 :: PubKeyHash
    -- ^ Owner que puede cerrar períodos
  , fddOracleRelayer         :: PubKeyHash
    -- ^ Oracle que proporciona feeds Pyth
  , fddFeeRecipient          :: PubKeyHash
    -- ^ Destinatario del 10% de fee
  , fddMinClaimCents         :: Integer
    -- ^ Mínimo para hacer claim (anti-dust)
  } deriving stock    (Show, Generic)
    deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseDividendDatum [('FranchiseDividendDatum, 0)]
PlutusTx.makeLift ''FranchiseDividendDatum

-- | Acciones que se pueden ejecutar.
data FranchiseDividendRedeemer
  = -- | Registrar ventas acumuladas del período (oracle)
    RecordPerformance
      { rpSalesUsdCents      :: Integer
      , rpCogsPercent        :: Integer
      , rpTimestamp          :: POSIXTime
      }
  | -- | Cerrar período y calcular dividendos (owner + oracles)
    ClosePeriod
      { cpArsUsdRate         :: Integer
      , cpPythTimestamp      :: POSIXTime
      }
  | -- | Holder cobra su dividendo
    ClaimDividend
      { cdHolder             :: PubKeyHash
      , cdTokenAmount        :: Integer
      , cdBatchId            :: Integer
      }
  | -- | Abrir nuevo período (owner, después que todos cobraron)
    OpenNewPeriod
      { onpNewBatchId        :: Integer
      }
  deriving stock    (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseDividendRedeemer
  [ ('RecordPerformance, 0)
  , ('ClosePeriod,      1)
  , ('ClaimDividend,    2)
  , ('OpenNewPeriod,    3)
  ]
PlutusTx.makeLift ''FranchiseDividendRedeemer

-- ---------------------------------------------------------------------------
-- CONSTANTES
-- ---------------------------------------------------------------------------

-- | Ventana de validez para datos POS: 1 hora.
{-# INLINABLE posFreshnessMs #-}
posFreshnessMs :: Integer
posFreshnessMs = 3_600_000

-- | Ventana de validez para Pyth: 2 minutos.
{-# INLINABLE pythFreshnessMs #-}
pythFreshnessMs :: Integer
pythFreshnessMs = 120_000

-- | Máximo de batches históricos a guardar on-chain.
{-# INLINABLE maxHistoryCount #-}
maxHistoryCount :: Integer
maxHistoryCount = 24  -- 2 años de histórico

-- ---------------------------------------------------------------------------
-- FUNCIONES DE VALIDACIÓN
-- ---------------------------------------------------------------------------

-- | Verifica que la transacción está firmada por el owner.
{-# INLINABLE signedByOwner #-}
signedByOwner :: FranchiseDividendDatum -> TxInfo -> Bool
signedByOwner dat info = txSignedBy info (fddOwner dat)

-- | Verifica que la transacción está firmada por el oracle relayer.
{-# INLINABLE signedByRelayer #-}
signedByRelayer :: FranchiseDividendDatum -> TxInfo -> Bool
signedByRelayer dat info = txSignedBy info (fddOracleRelayer dat)

-- | Verifica que el dato POS es reciente.
{-# INLINABLE isPosFresh #-}
isPosFresh :: POSIXTime -> POSIXTime -> Bool
isPosFresh lastUpdate currentTime =
  getPOSIXTime (currentTime - lastUpdate) < posFreshnessMs

-- | Verifica que el dato Pyth es reciente.
{-# INLINABLE isPythFresh #-}
isPythFresh :: POSIXTime -> POSIXTime -> Bool
isPythFresh lastUpdate currentTime =
  getPOSIXTime (currentTime - lastUpdate) < pythFreshnessMs

-- | Calcula ahorros mensuales totales en ARS centavos.
--   Formula: (salesUsd × (1 - cogs%)) × (ARS/USD)
{-# INLINABLE calculateMonthlyNetSavingsArs #-}
calculateMonthlyNetSavingsArs :: Integer -> Integer -> Integer -> Integer
calculateMonthlyNetSavingsArs salesUsdCents cogsPercent arsUsdCents =
  let netUsd = (salesUsdCents * (10000 - cogsPercent)) `divide` 10000
      netArs = (netUsd * arsUsdCents) `divide` 100
  in netArs

-- | Calcula dividendo por token en ARS centavos.
--   Formula: netSavings × (40% equity) / tokenSupply
{-# INLINABLE calculateDividendPerToken #-}
calculateDividendPerToken :: Integer -> Integer -> Integer -> Integer
calculateDividendPerToken netSavingsCents equityPercent tokenSupply =
  let forHolders = (netSavingsCents * equityPercent) `divide` 100
  in  forHolders `divide` tokenSupply

-- ---------------------------------------------------------------------------
-- VALIDADOR PRINCIPAL
-- ---------------------------------------------------------------------------

{-# INLINABLE mkValidator #-}
mkValidator :: FranchiseDividendDatum -> FranchiseDividendRedeemer -> ScriptContext -> Bool
mkValidator dat redeemer ctx =
  let info        = scriptContextTxInfo ctx
      currentTime = ivTo (txInfoValidRange info)
  in
  case redeemer of

    -- ------------------------------------------------------------------
    -- REGISTRAR PERFORMANCE: solo relayer, datos frescos (POS)
    -- ------------------------------------------------------------------
    RecordPerformance salesUsd cogsPercent ts ->
      traceIfFalse "NOT_RELAYER"      (signedByRelayer dat info)           &&
      traceIfFalse "INVALID_SALES"    (salesUsd > 0)                      &&
      traceIfFalse "INVALID_COGS"     (cogsPercent >= 0 && cogsPercent <= 10000) &&
      traceIfFalse "STALE_POS"        (isPosFresh ts (fromMilliSeconds (ivTo (txInfoValidRange info)))) &&
      traceIfFalse "NOT_OPEN"         (dbStatus (fddCurrentBatch dat) == BatchOpen)

    -- ------------------------------------------------------------------
    -- CERRAR PERÍODO: solo owner + relayer, Pyth validado
    -- ------------------------------------------------------------------
    ClosePeriod arsUsdRate pythTs ->
      traceIfFalse "NOT_OWNER"        (signedByOwner dat info)             &&
      traceIfFalse "NOT_RELAYER"      (signedByRelayer dat info)           &&
      traceIfFalse "INVALID_RATE"     (arsUsdRate > 0 && arsUsdRate <= 500_000) &&
      traceIfFalse "STALE_PYTH"       (isPythFresh pythTs (fromMilliSeconds (ivTo (txInfoValidRange info)))) &&
      traceIfFalse "NOT_OPEN"         (dbStatus (fddCurrentBatch dat) == BatchOpen) &&
      traceIfFalse "NO_SALES"         (dbTotalSalesUsdCents (fddCurrentBatch dat) > 0)

    -- ------------------------------------------------------------------
    -- CLAIM DIVIDENDO: holder firma, balance del batch es Pending
    -- ------------------------------------------------------------------
    ClaimDividend holder tokenAmount batchId ->
      traceIfFalse "NOT_HOLDER"       (txSignedBy info holder)             &&
      traceIfFalse "INVALID_AMOUNT"   (tokenAmount > 0)                   &&
      traceIfFalse "WRONG_BATCH"      (batchId == dbBatchId (fddCurrentBatch dat)) &&
      traceIfFalse "NOT_PENDING"      (dbStatus (fddCurrentBatch dat) == BatchPending) &&
      traceIfFalse "DUST"             (dbDivPerTokenCents (fddCurrentBatch dat) * tokenAmount >= fddMinClaimCents dat)

    -- ------------------------------------------------------------------
    -- ABRIR NUEVO PERÍODO: solo owner, batch anterior debe estar Paid
    -- ------------------------------------------------------------------
    OpenNewPeriod newBatchId ->
      traceIfFalse "NOT_OWNER"        (signedByOwner dat info)             &&
      traceIfFalse "NOT_PAID"         (dbStatus (fddCurrentBatch dat) == BatchPaid) &&
      traceIfFalse "INVALID_ID"       (newBatchId > dbBatchId (fddCurrentBatch dat)) &&
      traceIfFalse "HISTORY_FULL"     (fddHistoryCount dat < maxHistoryCount)

-- | Wrapper para el template Haskell de Plutus.
data FranchiseDividendDistributor
instance Scripts.ValidatorTypes FranchiseDividendDistributor where
  type instance DatumType    FranchiseDividendDistributor = FranchiseDividendDatum
  type instance RedeemerType FranchiseDividendDistributor = FranchiseDividendRedeemer

-- | Compiled typed validator.
typedValidator :: Scripts.TypedValidator FranchiseDividendDistributor
typedValidator = Scripts.mkTypedValidator @FranchiseDividendDistributor
  $$(PlutusTx.compile [|| mkValidator ||])
  $$(PlutusTx.compile [|| wrap ||])
  where
    wrap = Scripts.wrapValidator @FranchiseDividendDatum @FranchiseDividendRedeemer

-- | Validator sin tipo (para serialización).
validator :: Validator
validator = Scripts.validatorScript typedValidator

-- | Hash del validator.
validatorHash :: ValidatorHash
validatorHash = Scripts.validatorHash typedValidator

-- | Dirección on-chain del contrato.
validatorAddress :: Address
validatorAddress = scriptHashAddress validatorHash
