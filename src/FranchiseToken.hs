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

-- | FranchiseToken: Contrato principal de tokenización de derechos de franquicia.
--   Gestiona la emisión, quema y actualización de tokens FRAN respaldados
--   por revenue de franquicias reales en LATAM.
--
--   Adaptado de SolarChainToken.hs para franquicias.
--   Buildathon Cardano + Pyth Network — Buenos Aires, Marzo 2026.

module FranchiseToken
  ( FranchiseDatum (..)
  , FranchiseRedeemer (..)
  , typedValidator
  , validator
  , validatorHash
  , validatorAddress
  , franchiseTokenCurrencySymbol
  , franchiseTokenName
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

-- | Estado completo del contrato: representa un sistema de franquicias.
data FranchiseDatum = FranchiseDatum
  { -- Identificación del sistema de franquicias
    fdSystemId            :: BuiltinByteString
    -- ^ Identificador único (ej: "BURGER-KING-LATAM-2026")
  , fdFranchiseName       :: BuiltinByteString
    -- ^ Nombre del sistema (ej: "Burger King LATAM")
  , fdCountries           :: BuiltinByteString
    -- ^ Países operativos (ej: "AR,BR,MX,CO")

    -- Información de franquicias
  , fdTotalFranchiseCount :: Integer
    -- ^ Cantidad total de franquicias existentes (ej: 50)
  , fdTokenizedFranchises :: Integer
    -- ^ Franquicias tokenizadas en este contrato (ej: 10)
  , fdAverageRevenueUsdMo :: Integer
    -- ^ Ingresos promedio por franquicia/mes en centavos USD
    -- (ej: 15_000_000 = $150,000 USD)

    -- Tokenización
  , fdTotalTokenSupply    :: Integer
    -- ^ Supply total emitido (ej: 1_000_000)
  , fdTokensReserved      :: Integer
    -- ^ Tokens en reserva (team, bonificaciones, etc.)
  , fdEquityRepresentation :: Integer
    -- ^ % del equity de franquicias tokenizadas (ej: 40 = 40%)

    -- Datos de performance validados por Pyth
  , fdLastSalesUsdCents   :: Integer
    -- ^ Última venta promedio reportada (en centavos USD)
  , fdCostOfGoodsSoldPct  :: Integer
    -- ^ COGS como % (ej: 5000 = 50%)
  , fdPriceArsUsdCents    :: Integer
    -- ^ Tipo de cambio ARS/USD × 100 (ej: 2250 = $22.50)

    -- Timestamps
  , fdLastSalesUpdateMs   :: POSIXTime
    -- ^ Último update de ventas (POS data)
  , fdLastPythUpdateMs    :: POSIXTime
    -- ^ Último update de Pyth
  , fdLastDividendMs      :: POSIXTime
    -- ^ Última distribución de dividendos

    -- Administración
  , fdOwner               :: PubKeyHash
    -- ^ Franquiciador (administrador del contrato)
  , fdOracleRelayer       :: PubKeyHash
    -- ^ Autorizado para actualizar datos
  , fdPaused              :: Bool
    -- ^ Pausado (emergencia)
  } deriving stock    (Show, Generic)
    deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseDatum [('FranchiseDatum, 0)]
PlutusTx.makeLift ''FranchiseDatum

-- | Acciones que se pueden ejecutar en el contrato.
data FranchiseRedeemer
  = -- | Emitir tokens nuevos (solo owner)
    IssueTokens
      { irAmount      :: Integer      -- ^ Tokens a emitir
      , irRecipient   :: PubKeyHash   -- ^ Inversor destinatario
      }
  | -- | Quemar tokens (desinversión)
    BurnTokens
      { brAmount      :: Integer      -- ^ Tokens a quemar
      }
  | -- | Actualizar datos de performance de franquicias (oracle)
    UpdatePerformance
      { upSalesUsdCents :: Integer    -- ^ Ventas en centavos USD
      , upCogsPercent   :: Integer    -- ^ COGS %
      , upTimestamp     :: POSIXTime  -- ^ Timestamp del POS
      }
  | -- | Actualizar precios de Pyth (oracle)
    UpdatePythPrices
      { uppArsUsd     :: Integer      -- ^ ARS/USD × 100
      , uppTimestamp  :: POSIXTime    -- ^ Timestamp Pyth
      }
  | -- | Pausar o reanudar (solo owner)
    SetPaused Bool
  | -- | Actualizar oracle relayer autorizado (solo owner)
    UpdateRelayer PubKeyHash
  deriving stock    (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseRedeemer
  [ ('IssueTokens,       0)
  , ('BurnTokens,        1)
  , ('UpdatePerformance, 2)
  , ('UpdatePythPrices,  3)
  , ('SetPaused,         4)
  , ('UpdateRelayer,     5)
  ]
PlutusTx.makeLift ''FranchiseRedeemer

-- ---------------------------------------------------------------------------
-- CONSTANTES
-- ---------------------------------------------------------------------------

-- | Nombre del token FRAN en Cardano.
{-# INLINABLE franchiseTokenName #-}
franchiseTokenName :: TokenName
franchiseTokenName = TokenName "FRAN"

-- | Ventana de validez para datos POS: 1 hora en ms.
{-# INLINABLE posFreshnessMs #-}
posFreshnessMs :: Integer
posFreshnessMs = 3_600_000

-- | Ventana de validez para precios Pyth: 2 minutos en ms.
{-# INLINABLE pythFreshnessMs #-}
pythFreshnessMs :: Integer
pythFreshnessMs = 120_000

-- | Supply máximo total de tokens FRAN.
{-# INLINABLE maxTokenSupply #-}
maxTokenSupply :: Integer
maxTokenSupply = 1_000_000

-- | Máximo de franquicias razonables: 10,000.
{-# INLINABLE maxFranchiseCount #-}
maxFranchiseCount :: Integer
maxFranchiseCount = 10_000

-- ---------------------------------------------------------------------------
-- LÓGICA DE VALIDACIÓN
-- ---------------------------------------------------------------------------

-- | Verifica que la transacción está firmada por el owner.
{-# INLINABLE signedByOwner #-}
signedByOwner :: FranchiseDatum -> TxInfo -> Bool
signedByOwner dat info = txSignedBy info (fdOwner dat)

-- | Verifica que la transacción está firmada por el oracle relayer.
{-# INLINABLE signedByRelayer #-}
signedByRelayer :: FranchiseDatum -> TxInfo -> Bool
signedByRelayer dat info = txSignedBy info (fdOracleRelayer dat)

-- | Verifica que el dato POS es reciente (< 1 hora).
{-# INLINABLE isPosFresh #-}
isPosFresh :: POSIXTime -> POSIXTime -> Bool
isPosFresh lastUpdate currentTime =
  getPOSIXTime (currentTime - lastUpdate) < posFreshnessMs

-- | Verifica que el precio de Pyth es reciente (< 2 minutos).
{-# INLINABLE isPythFresh #-}
isPythFresh :: POSIXTime -> POSIXTime -> Bool
isPythFresh lastUpdate currentTime =
  getPOSIXTime (currentTime - lastUpdate) < pythFreshnessMs

-- | Calcula dividendo mensual por token en centavos USD.
--   Formula: ((sales - cogs) × franchises × equity%) / total_tokens
{-# INLINABLE calculateMonthlyDividendCents #-}
calculateMonthlyDividendCents :: FranchiseDatum -> Integer
calculateMonthlyDividendCents dat =
  let salesPerFranch = fdLastSalesUsdCents dat
      cogsPercent = fdCostOfGoodsSoldPct dat
      franchiseCount = fdTokenizedFranchises dat
      equityPct = fdEquityRepresentation dat
      
      -- Ingresos netos por franquicia: sales × (1 - cogs%)
      netPerFranch = (salesPerFranch * (10000 - cogsPercent)) `divide` 10000
      
      -- Total neto de todas las franquicias
      totalNet = netPerFranch * franchiseCount
      
      -- Porción para token holders (ej: 40% equity)
      forHolders = (totalNet * equityPct) `divide` 100
      
      -- Por token
      divPerToken = forHolders `divide` fdTotalTokenSupply dat
  in divPerToken

-- ---------------------------------------------------------------------------
-- VALIDADOR PRINCIPAL
-- ---------------------------------------------------------------------------

{-# INLINABLE mkValidator #-}
mkValidator :: FranchiseDatum -> FranchiseRedeemer -> ScriptContext -> Bool
mkValidator dat redeemer ctx =
  let info        = scriptContextTxInfo ctx
      currentTime = ivTo (txInfoValidRange info)
  in
  -- Verificar que el contrato no está pausado (excepto para el owner)
  traceIfFalse "PAUSED" (not (fdPaused dat) || signedByOwner dat info) &&

  case redeemer of

    -- ------------------------------------------------------------------
    -- EMITIR TOKENS: solo owner, dentro del supply máximo
    -- ------------------------------------------------------------------
    IssueTokens amount _recipient ->
      traceIfFalse "NOT_OWNER"      (signedByOwner dat info)        &&
      traceIfFalse "INVALID_AMOUNT" (amount > 0)                    &&
      traceIfFalse "EXCEEDS_SUPPLY" (fdTotalTokenSupply dat + amount <= maxTokenSupply) &&
      traceIfFalse "PAUSED"         (not (fdPaused dat))

    -- ------------------------------------------------------------------
    -- QUEMAR TOKENS: cualquier holder, dentro del supply emitido
    -- ------------------------------------------------------------------
    BurnTokens amount ->
      traceIfFalse "INVALID_AMOUNT"  (amount > 0)                               &&
      traceIfFalse "EXCEEDS_SUPPLY"  (amount <= fdTotalTokenSupply dat)

    -- ------------------------------------------------------------------
    -- ACTUALIZAR PERFORMANCE: solo oracle relayer, datos frescos
    -- ------------------------------------------------------------------
    UpdatePerformance salesUsd cogsPercent ts ->
      traceIfFalse "NOT_RELAYER"     (signedByRelayer dat info)                 &&
      traceIfFalse "INVALID_SALES"   (salesUsd > 0)                            &&
      traceIfFalse "INVALID_COGS"    (cogsPercent >= 0 && cogsPercent <= 10000) &&
      traceIfFalse "STALE_POS"       (isPosFresh ts (fromMilliSeconds (ivTo (txInfoValidRange info))))

    -- ------------------------------------------------------------------
    -- ACTUALIZAR PRECIOS PYTH: solo oracle relayer, precios razonables
    -- ------------------------------------------------------------------
    UpdatePythPrices arsUsd ts ->
      traceIfFalse "NOT_RELAYER"     (signedByRelayer dat info)                 &&
      traceIfFalse "INVALID_ARUSD"   (arsUsd > 0)                              &&
      traceIfFalse "STALE_PYTH"      (isPythFresh ts (fromMilliSeconds (ivTo (txInfoValidRange info)))) &&
      -- ARS/USD razonable: entre 5 y 5000 ARS/USD
      traceIfFalse "ARSLUSD_RANGE"   (arsUsd >= 500 && arsUsd <= 500_000)

    -- ------------------------------------------------------------------
    -- PAUSAR / REANUDAR: solo owner
    -- ------------------------------------------------------------------
    SetPaused _ ->
      traceIfFalse "NOT_OWNER" (signedByOwner dat info)

    -- ------------------------------------------------------------------
    -- CAMBIAR RELAYER: solo owner
    -- ------------------------------------------------------------------
    UpdateRelayer _ ->
      traceIfFalse "NOT_OWNER" (signedByOwner dat info)

-- | Wrapper para el template Haskell de Plutus.
data FranchiseChain
instance Scripts.ValidatorTypes FranchiseChain where
  type instance DatumType    FranchiseChain = FranchiseDatum
  type instance RedeemerType FranchiseChain = FranchiseRedeemer

-- | Compiled typed validator.
typedValidator :: Scripts.TypedValidator FranchiseChain
typedValidator = Scripts.mkTypedValidator @FranchiseChain
  $$(PlutusTx.compile [|| mkValidator ||])
  $$(PlutusTx.compile [|| wrap ||])
  where
    wrap = Scripts.wrapValidator @FranchiseDatum @FranchiseRedeemer

-- | Validator sin tipo (para serialización).
validator :: Validator
validator = Scripts.validatorScript typedValidator

-- | Hash del validator.
validatorHash :: ValidatorHash
validatorHash = Scripts.validatorHash typedValidator

-- | Dirección on-chain del contrato.
validatorAddress :: Address
validatorAddress = scriptHashAddress validatorHash

-- | Currency symbol para los tokens FRAN (minting policy hash).
franchiseTokenCurrencySymbol :: CurrencySymbol
franchiseTokenCurrencySymbol = CurrencySymbol (getValidatorHash validatorHash)
