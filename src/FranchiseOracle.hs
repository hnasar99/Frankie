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

-- | FranchiseOracle: Integración con Pyth Network para franquicias.
--   Publica feeds de: ARS/USD, Ventas por franquicia, Precios commodities, Satisfacción del cliente.
--   Adaptado de EnergyOracle.hs.
--   Buildathon Cardano + Pyth Network — Buenos Aires, Marzo 2026.

module FranchiseOracle
  ( PythFranchiseFeedId (..)
  , FranchiseFeedState (..)
  , FranchiseOracleDatum (..)
  , FranchiseOracleRedeemer (..)
  , typedOracleValidator
  , oracleValidator
  , oracleValidatorHash
  , oracleAddress
  -- * Helpers exportados
  , isDataFresh
  , isConfidenceAcceptable
  , validateFeed
  , calculateDividendFromSales
  ) where

import           Data.Aeson           (FromJSON, ToJSON)
import           GHC.Generics         (Generic)
import           Ledger               hiding (singleton)
import qualified Ledger.Typed.Scripts as Scripts
import qualified PlutusTx
import           PlutusTx.Prelude     hiding (Semigroup (..), unless)
import           Prelude              (Show)

-- ---------------------------------------------------------------------------
-- TIPOS: FEEDS DE PYTH PARA FRANQUICIAS
-- ---------------------------------------------------------------------------

-- | Identificadores de feeds Pyth que usamos en franquicias.
data PythFranchiseFeedId
  = FeedArsUsd                          -- ^ ARS/USD exchange rate
  | FeedAverageSalesPerFranchise        -- ^ Ventas promedio por franquicia (USD/mes)
  | FeedCommodityPrice                  -- ^ Precio de insumos principales
  | FeedCustomerSatisfaction            -- ^ NPS o satisfacción (%)
  deriving stock    (Show, Generic, Eq, Ord)
  deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''PythFranchiseFeedId
  [ ('FeedArsUsd,                     0)
  , ('FeedAverageSalesPerFranchise,   1)
  , ('FeedCommodityPrice,             2)
  , ('FeedCustomerSatisfaction,       3)
  ]
PlutusTx.makeLift ''PythFranchiseFeedId

-- | Estado de un feed individual publicado en el contrato.
data FranchiseFeedState = FranchiseFeedState
  { ffsId               :: PythFranchiseFeedId
    -- ^ Qué feed es
  , ffsPriceCents       :: Integer
    -- ^ Precio en centavos (× 100) para evitar decimales
    --   ARS/USD: 2250 = $22.50
    --   Sales: 15_000_000 = $150,000 USD
    --   Commodity: 250 = $2.50/unidad
    --   Satisfaction: 8500 = 85%
  , ffsConfidencePPM    :: Integer
    -- ^ Nivel de confianza en partes por millón (PPM)
    --   < 10000 PPM = < 1% incertidumbre = ACEPTABLE
  , ffsPublishTimeMs    :: POSIXTime
    -- ^ Timestamp de publicación en Pyth (ms POSIX)
  , ffsOnChainTimeMs    :: POSIXTime
    -- ^ Timestamp de cuando se subió a Cardano
  , ffsExponent         :: Integer
    -- ^ Exponente de precio (Pyth usa exponent negativo)
  } deriving stock    (Show, Generic)
    deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseFeedState [('FranchiseFeedState, 0)]
PlutusTx.makeLift ''FranchiseFeedState

-- ---------------------------------------------------------------------------
-- DATUM Y REDEEMER DEL ORACLE
-- ---------------------------------------------------------------------------

-- | Estado completo del oracle on-chain.
data FranchiseOracleDatum = FranchiseOracleDatum
  { fodFeedArsUsd                  :: FranchiseFeedState
    -- ^ Último precio ARS/USD validado
  , fodFeedAverageSalesPerFranchise :: FranchiseFeedState
    -- ^ Último dato de ventas promedio validado
  , fodFeedCommodityPrice          :: FranchiseFeedState
    -- ^ Último precio commodities validado
  , fodFeedCustomerSatisfaction    :: FranchiseFeedState
    -- ^ Última satisfacción validada
  , fodAuthorizedRelayer           :: PubKeyHash
    -- ^ Única clave autorizada para actualizar feeds
  , fodOwner                       :: PubKeyHash
    -- ^ Owner que puede cambiar el relayer o pausar
  , fodUpdateCount                 :: Integer
    -- ^ Contador de actualizaciones (para auditoría)
  , fodIsPaused                    :: Bool
    -- ^ Oracle en pausa (emergencia)
  } deriving stock    (Show, Generic)
    deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseOracleDatum [('FranchiseOracleDatum, 0)]
PlutusTx.makeLift ''FranchiseOracleDatum

-- | Acciones del oracle.
data FranchiseOracleRedeemer
  = -- | Actualizar uno o más feeds (solo relayer)
    UpdateFeeds
      { uofArsUsd     :: Maybe FranchiseFeedState
      , uofSales      :: Maybe FranchiseFeedState
      , uofCommodity  :: Maybe FranchiseFeedState
      , uofSatisfaction :: Maybe FranchiseFeedState
      }
  | -- | Cambiar relayer autorizado (solo owner)
    ChangeRelayer PubKeyHash
  | -- | Pausar o reanudar (solo owner)
    PauseOracle Bool
  deriving stock    (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseOracleRedeemer
  [ ('UpdateFeeds,   0)
  , ('ChangeRelayer, 1)
  , ('PauseOracle,   2)
  ]
PlutusTx.makeLift ''FranchiseOracleRedeemer

-- ---------------------------------------------------------------------------
-- CONSTANTES
-- ---------------------------------------------------------------------------

-- | Máxima antigüedad para datos POS: 1 hora en ms.
{-# INLINABLE maxFeedAgeMsPos #-}
maxFeedAgeMsPos :: Integer
maxFeedAgeMsPos = 3_600_000

-- | Máxima antigüedad para ARS/USD: 2 minutos en ms.
{-# INLINABLE maxFeedAgeMsArsUsd #-}
maxFeedAgeMsArsUsd :: Integer
maxFeedAgeMsArsUsd = 120_000

-- | Confianza máxima aceptable en PPM (< 1%).
{-# INLINABLE maxConfidencePPM #-}
maxConfidencePPM :: Integer
maxConfidencePPM = 10_000

-- ---------------------------------------------------------------------------
-- FUNCIONES DE VALIDACIÓN (exportadas)
-- ---------------------------------------------------------------------------

-- | Verifica que un feed no es demasiado antiguo.
{-# INLINABLE isDataFresh #-}
isDataFresh :: FranchiseFeedState  -- ^ Feed a verificar
            -> POSIXTime           -- ^ Tiempo actual del bloque
            -> Integer             -- ^ Max antigüedad en ms
            -> Bool
isDataFresh feed currentTime maxAgeMs =
  let ageMs = getPOSIXTime (currentTime - ffsPublishTimeMs feed)
  in  ageMs >= 0 && ageMs <= maxAgeMs

-- | Verifica que la confianza de Pyth es aceptable.
{-# INLINABLE isConfidenceAcceptable #-}
isConfidenceAcceptable :: FranchiseFeedState -> Integer -> Bool
isConfidenceAcceptable feed maxPPM =
  ffsConfidencePPM feed >= 0 && ffsConfidencePPM feed <= maxPPM

-- | Precio positivo.
{-# INLINABLE isPricePositive #-}
isPricePositive :: FranchiseFeedState -> Bool
isPricePositive feed = ffsPriceCents feed > 0

-- | Validación completa de un feed (frescura + confianza + precio válido).
{-# INLINABLE validateFeed #-}
validateFeed :: FranchiseFeedState
             -> POSIXTime  -- ^ Tiempo actual
             -> Integer    -- ^ Max antigüedad permitida en ms
             -> Integer    -- ^ Max PPM permitida
             -> Bool
validateFeed feed currentTime maxAge maxPPM =
  isPricePositive feed             &&
  isDataFresh feed currentTime maxAge &&
  isConfidenceAcceptable feed maxPPM

-- | Calcula dividendo basado en ventas.
--   Formula: (sales - cogs%) × franchiseCount × equity% / tokenSupply
{-# INLINABLE calculateDividendFromSales #-}
calculateDividendFromSales :: Integer    -- ^ Sales USD cents per franchise
                           -> Integer    -- ^ Franchise count
                           -> Integer    -- ^ COGS percent (5000 = 50%)
                           -> Integer    -- ^ Equity % (4000 = 40%)
                           -> Integer    -- ^ Token supply
                           -> Integer    -- ^ Dividend per token (USD cents)
calculateDividendFromSales salesCents franchiseCount cogsPercent equityPercent tokenSupply =
  let netPerFranchise = (salesCents * (10000 - cogsPercent)) `divide` 10000
      totalNet = netPerFranchise * franchiseCount
      forHolders = (totalNet * equityPercent) `divide` 100
  in forHolders `divide` tokenSupply

-- ---------------------------------------------------------------------------
-- VALIDADOR DEL ORACLE
-- ---------------------------------------------------------------------------

{-# INLINABLE mkFranchiseOracleValidator #-}
mkFranchiseOracleValidator :: FranchiseOracleDatum -> FranchiseOracleRedeemer -> ScriptContext -> Bool
mkFranchiseOracleValidator dat redeemer ctx =
  let info        = scriptContextTxInfo ctx
      currentTime = fromMilliSeconds $ ivTo (txInfoValidRange info)
      isRelayer   = txSignedBy info (fodAuthorizedRelayer dat)
      isOwner     = txSignedBy info (fodOwner dat)
  in
  -- Contrato no pausado (excepto owner puede despausarlo)
  traceIfFalse "ORACLE_PAUSED"  (not (fodIsPaused dat) || isOwner) &&

  case redeemer of

    -- ----------------------------------------------------------------
    -- ACTUALIZAR FEEDS: solo relayer, cada feed validado individualmente
    -- ----------------------------------------------------------------
    UpdateFeeds mArsUsd mSales mCommodity mSatisfaction ->
      traceIfFalse "NOT_RELAYER" isRelayer &&

      -- Si vienen datos ARS/USD: validar frescura y confianza
      traceIfFalse "BAD_ARSUSD" (case mArsUsd of
        Nothing   -> True
        Just feed -> validateFeed feed currentTime maxFeedAgeMsArsUsd maxConfidencePPM &&
                     -- Rango razonable: 5–5000 ARS/USD
                     ffsPriceCents feed >= 500 && ffsPriceCents feed <= 500_000
      ) &&

      -- Si vienen datos sales: validar (razonable: $50k-$500k USD/mes)
      traceIfFalse "BAD_SALES" (case mSales of
        Nothing   -> True
        Just feed -> validateFeed feed currentTime maxFeedAgeMsPos maxConfidencePPM &&
                     ffsPriceCents feed >= 5_000_000 && ffsPriceCents feed <= 50_000_000
      ) &&

      -- Si vienen datos commodity: validar (razonable: $10-$500/unidad)
      traceIfFalse "BAD_COMMODITY" (case mCommodity of
        Nothing   -> True
        Just feed -> validateFeed feed currentTime maxFeedAgeMsPos maxConfidencePPM &&
                     ffsPriceCents feed >= 1_000 && ffsPriceCents feed <= 50_000
      ) &&

      -- Si vienen datos satisfacción: validar (0-100%, 0-10000 en centavos)
      traceIfFalse "BAD_SATISFACTION" (case mSatisfaction of
        Nothing   -> True
        Just feed -> validateFeed feed currentTime maxFeedAgeMsPos maxConfidencePPM &&
                     ffsPriceCents feed >= 0 && ffsPriceCents feed <= 10_000
      )

    -- ----------------------------------------------------------------
    -- CAMBIAR RELAYER: solo owner
    -- ----------------------------------------------------------------
    ChangeRelayer _ ->
      traceIfFalse "NOT_OWNER" isOwner

    -- ----------------------------------------------------------------
    -- PAUSAR / REANUDAR: solo owner
    -- ----------------------------------------------------------------
    PauseOracle _ ->
      traceIfFalse "NOT_OWNER" isOwner

-- | Wrapper estándar Plutus.
data FranchiseOracleTypes
instance Scripts.ValidatorTypes FranchiseOracleTypes where
  type instance DatumType    FranchiseOracleTypes = FranchiseOracleDatum
  type instance RedeemerType FranchiseOracleTypes = FranchiseOracleRedeemer

typedOracleValidator :: Scripts.TypedValidator FranchiseOracleTypes
typedOracleValidator = Scripts.mkTypedValidator @FranchiseOracleTypes
  $$(PlutusTx.compile [|| mkFranchiseOracleValidator ||])
  $$(PlutusTx.compile [|| wrap ||])
  where
    wrap = Scripts.wrapValidator @FranchiseOracleDatum @FranchiseOracleRedeemer

oracleValidator :: Validator
oracleValidator = Scripts.validatorScript typedOracleValidator

oracleValidatorHash :: ValidatorHash
oracleValidatorHash = Scripts.validatorHash typedOracleValidator

oracleAddress :: Address
oracleAddress = scriptHashAddress oracleValidatorHash
