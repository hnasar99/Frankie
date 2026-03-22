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

-- | FranchiseSecondaryMarket: Mercado P2P para trading de tokens FRAN.
--   Permite a inversores intercambiar tokens entre sí, con price discovery basado en oracle.
--   Adaptado de SecondaryMarket.hs.
--   Buildathon Cardano + Pyth Network — Buenos Aires, Marzo 2026.

module FranchiseSecondaryMarket
  ( TokenOrder (..)
  , OrderStatus (..)
  , FranchiseMarketDatum (..)
  , FranchiseMarketRedeemer (..)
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

-- | Una orden de compra/venta de tokens FRAN.
data TokenOrder = TokenOrder
  { toOrderId            :: Integer        -- ^ ID único (timestamp-based)
  , toSeller             :: PubKeyHash     -- ^ Quién vende
  , toTokenAmount        :: Integer        -- ^ Cuántos tokens
  , toPricePerTokenCents :: Integer        -- ^ Precio en ARS centavos
  , toCreatedMs          :: POSIXTime      -- ^ Timestamp de creación
  , toExpiresMs          :: POSIXTime      -- ^ Cuándo expira
  , toStatus             :: OrderStatus    -- ^ Estado actual
  , toMinBuyAmount       :: Integer        -- ^ Mínimo de compra
  } deriving stock    (Show, Generic)
    deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''TokenOrder [('TokenOrder, 0)]
PlutusTx.makeLift ''TokenOrder

-- | Estados posibles de una orden.
data OrderStatus
  = OrderActive                   -- ^ Activa, esperando comprador
  | OrderFilled                   -- ^ Completada
  | OrderCancelled                -- ^ Cancelada por vendedor
  | OrderExpired                  -- ^ Expiró
  deriving stock    (Show, Generic, Eq)
  deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''OrderStatus
  [ ('OrderActive,    0)
  , ('OrderFilled,    1)
  , ('OrderCancelled, 2)
  , ('OrderExpired,   3)
  ]
PlutusTx.makeLift ''OrderStatus

-- | Datum del mercado secundario.
data FranchiseMarketDatum = FranchiseMarketDatum
  { -- Identificación
    fmdSystemId              :: BuiltinByteString
    -- ^ ID del sistema de franquicias
  , fmdOrders                :: [TokenOrder]
    -- ^ Lista de órdenes activas (máx 50)
  , fmdOraclePriceCents      :: Integer
    -- ^ Precio de referencia del oracle en ARS centavos
  , fmdOracleUpdateMs        :: POSIXTime
    -- ^ Timestamp del último update del precio oracle
    
    -- Estadísticas
  , fmdTotalVolumeCents      :: Integer
    -- ^ Volumen total acumulado (ARS centavos)
  , fmdTotalTrades           :: Integer
    -- ^ Cantidad total de trades completados
    
    -- Administración
  , fmdOwner                 :: PubKeyHash
    -- ^ Recibe 2% de fee de cada trade
  , fmdFeeRelayer            :: PubKeyHash
    -- ^ Actualiza precio oracle
  , fmdMaxOrdersActive       :: Integer
    -- ^ Máximo de órdenes abiertas simultáneas
  , fmdIsActive              :: Bool
    -- ^ ¿Mercado activo?
  } deriving stock    (Show, Generic)
    deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseMarketDatum [('FranchiseMarketDatum, 0)]
PlutusTx.makeLift ''FranchiseMarketDatum

-- | Acciones que se pueden ejecutar.
data FranchiseMarketRedeemer
  = -- | Poner orden de venta
    PlaceSellOrder TokenOrder
  | -- | Completar una orden (buyer compra a seller)
    FillOrder
      { foOrderId       :: Integer
      , foBuyer         :: PubKeyHash
      , foAmountBought  :: Integer
      }
  | -- | Cancelar orden pendiente (solo seller)
    CancelOrder
      { coOrderId       :: Integer
      , coSeller        :: PubKeyHash
      }
  | -- | Actualizar precio oracle (solo fee relayer)
    UpdateOraclePrice
      { uopPriceCents   :: Integer
      , uopTimestamp    :: POSIXTime
      }
  | -- | Pausar o reanudar el mercado (solo owner)
    SetMarketActive Bool
  deriving stock    (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

PlutusTx.makeIsDataIndexed ''FranchiseMarketRedeemer
  [ ('PlaceSellOrder,   0)
  , ('FillOrder,        1)
  , ('CancelOrder,      2)
  , ('UpdateOraclePrice, 3)
  , ('SetMarketActive,  4)
  ]
PlutusTx.makeLift ''FranchiseMarketRedeemer

-- ---------------------------------------------------------------------------
-- CONSTANTES
-- ---------------------------------------------------------------------------

-- | Fee del protocolo: 2%.
{-# INLINABLE protocolFeePct #-}
protocolFeePct :: Integer
protocolFeePct = 200  -- 200 = 2%

-- | Precio mínimo de orden: 1 token.
{-# INLINABLE minOrderTokens #-}
minOrderTokens :: Integer
minOrderTokens = 1_000

-- | Validez máxima de una orden: 30 días.
{-# INLINABLE maxOrderValidityMs #-}
maxOrderValidityMs :: Integer
maxOrderValidityMs = 30 * 24 * 60 * 60 * 1000  -- 30 días en ms

-- | Desviación máxima permitida del precio oracle: ±50%.
{-# INLINABLE maxPriceDeviationPct #-}
maxPriceDeviationPct :: Integer
maxPriceDeviationPct = 5000  -- 5000 = 50%

-- ---------------------------------------------------------------------------
-- FUNCIONES DE VALIDACIÓN
-- ---------------------------------------------------------------------------

-- | Verifica que la transacción está firmada por el owner.
{-# INLINABLE signedByOwner #-}
signedByOwner :: FranchiseMarketDatum -> TxInfo -> Bool
signedByOwner dat info = txSignedBy info (fmdOwner dat)

-- | Verifica que la transacción está firmada por el fee relayer.
{-# INLINABLE signedByRelayer #-}
signedByRelayer :: FranchiseMarketDatum -> TxInfo -> Bool
signedByRelayer dat info = txSignedBy info (fmdFeeRelayer dat)

-- | Calcula el fee del protocolo (2%).
{-# INLINABLE calculateProtocolFee #-}
calculateProtocolFee :: Integer -> Integer
calculateProtocolFee tradeValueCents =
  (tradeValueCents * protocolFeePct) `divide` 10000

-- | Verifica que el precio está dentro de rango del oracle (±50%).
{-# INLINABLE isPriceReasonable #-}
isPriceReasonable :: Integer -> Integer -> Bool
isPriceReasonable orderPriceCents oraclePriceCents =
  let minPrice = (oraclePriceCents * (10000 - maxPriceDeviationPct)) `divide` 10000
      maxPrice = (oraclePriceCents * (10000 + maxPriceDeviationPct)) `divide` 10000
  in  orderPriceCents >= minPrice && orderPriceCents <= maxPrice

-- | Verifica que la orden no ha expirado.
{-# INLINABLE isOrderActive #-}
isOrderActive :: TokenOrder -> POSIXTime -> Bool
isOrderActive order currentTime =
  currentTime <= toExpiresMs order &&
  toStatus order == OrderActive

-- | Verifica que la cantidad no excede el disponible en la orden.
{-# INLINABLE isValidAmount #-}
isValidAmount :: TokenOrder -> Integer -> Bool
isValidAmount order amount =
  amount > 0 &&
  amount >= toMinBuyAmount order &&
  amount <= toTokenAmount order

-- ---------------------------------------------------------------------------
-- VALIDADOR PRINCIPAL
-- ---------------------------------------------------------------------------

{-# INLINABLE mkValidator #-}
mkValidator :: FranchiseMarketDatum -> FranchiseMarketRedeemer -> ScriptContext -> Bool
mkValidator dat redeemer ctx =
  let info        = scriptContextTxInfo ctx
      currentTime = ivTo (txInfoValidRange info)
  in
  -- Mercado debe estar activo (excepto para owner)
  traceIfFalse "MARKET_PAUSED" (fmdIsActive dat || signedByOwner dat info) &&

  case redeemer of

    -- ------------------------------------------------------------------
    -- PONER ORDEN DE VENTA
    -- ------------------------------------------------------------------
    PlaceSellOrder order ->
      traceIfFalse "ORDER_SELLER_UNSIGNED" (txSignedBy info (toSeller order)) &&
      traceIfFalse "INVALID_TOKEN_AMOUNT" (toTokenAmount order >= minOrderTokens) &&
      traceIfFalse "INVALID_PRICE" (toPricePerTokenCents order > 0) &&
      traceIfFalse "PRICE_OUT_OF_RANGE" (isPriceReasonable (toPricePerTokenCents order) (fmdOraclePriceCents dat)) &&
      traceIfFalse "INVALID_MIN_BUY" (toMinBuyAmount order > 0 && toMinBuyAmount order <= toTokenAmount order) &&
      traceIfFalse "EXPIRED_ORDER" (toCreatedMs order <= fromMilliSeconds (ivTo (txInfoValidRange info))) &&
      traceIfFalse "VALIDITY_TOO_LONG" (getPOSIXTime (toExpiresMs order - toCreatedMs order) <= maxOrderValidityMs) &&
      traceIfFalse "TOO_MANY_ORDERS" (length (fmdOrders dat) < fromIntegral (fmdMaxOrdersActive dat))

    -- ------------------------------------------------------------------
    -- LLENAR ORDEN (comprador)
    -- ------------------------------------------------------------------
    FillOrder orderId buyer amountBought ->
      traceIfFalse "BUYER_UNSIGNED" (txSignedBy info buyer) &&
      traceIfFalse "INVALID_AMOUNT" (amountBought > 0) &&
      traceIfFalse "MARKET_CLOSED" (fmdIsActive dat)

    -- ------------------------------------------------------------------
    -- CANCELAR ORDEN (solo vendedor)
    -- ------------------------------------------------------------------
    CancelOrder orderId seller ->
      traceIfFalse "SELLER_UNSIGNED" (txSignedBy info seller)

    -- ------------------------------------------------------------------
    -- ACTUALIZAR PRECIO ORACLE (solo relayer)
    -- ------------------------------------------------------------------
    UpdateOraclePrice newPrice ts ->
      traceIfFalse "NOT_RELAYER" (signedByRelayer dat info) &&
      traceIfFalse "INVALID_PRICE" (newPrice > 0) &&
      -- Precio no puede subir/bajar más de 50% entre updates consecutivos
      traceIfFalse "PRICE_SPIKE" (isPriceReasonable newPrice (fmdOraclePriceCents dat))

    -- ------------------------------------------------------------------
    -- PAUSAR / REANUDAR MERCADO (solo owner)
    -- ------------------------------------------------------------------
    SetMarketActive _ ->
      traceIfFalse "NOT_OWNER" (signedByOwner dat info)

-- | Wrapper para el template Haskell de Plutus.
data FranchiseSecondaryMarket
instance Scripts.ValidatorTypes FranchiseSecondaryMarket where
  type instance DatumType    FranchiseSecondaryMarket = FranchiseMarketDatum
  type instance RedeemerType FranchiseSecondaryMarket = FranchiseMarketRedeemer

-- | Compiled typed validator.
typedValidator :: Scripts.TypedValidator FranchiseSecondaryMarket
typedValidator = Scripts.mkTypedValidator @FranchiseSecondaryMarket
  $$(PlutusTx.compile [|| mkValidator ||])
  $$(PlutusTx.compile [|| wrap ||])
  where
    wrap = Scripts.wrapValidator @FranchiseMarketDatum @FranchiseMarketRedeemer

-- | Validator sin tipo (para serialización).
validator :: Validator
validator = Scripts.validatorScript typedValidator

-- | Hash del validator.
validatorHash :: ValidatorHash
validatorHash = Scripts.validatorHash typedValidator

-- | Dirección on-chain del contrato.
validatorAddress :: Address
validatorAddress = scriptHashAddress validatorHash
