{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE NoImplicitPrelude #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeApplications #-}
{-# LANGUAGE TypeFamilies #-}

-- | Deploy.hs: Serialización de contratos Plutus a archivos .plutus
--   Ejecutar: cabal run franchisechain-deploy
--   Genera: scripts/out/*.plutus
--   Buildathon Cardano + Pyth Network — Buenos Aires, Marzo 2026.

module Main where

import Cardano.Api
import Cardano.Api.Shelley (PlutusScript (..))
import Codec.Serialise (serialise)
import Data.ByteString.Lazy qualified as LBS
import Data.ByteString.Short qualified as SBS
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>))

import qualified Ledger.V2 as Ledger
import qualified Plutus.Script.Utils.V2.Scripts as Scripts
import qualified Plutus.V2.Ledger.Api as PV2
import PlutusTx.Prelude hiding (Semigroup (..), unless)

import FranchiseToken
import FranchiseOracle
import FranchiseDividendDistributor
import FranchiseSecondaryMarket

-- ─────────────────────────────────────────────────────────────────────────
-- MAIN
-- ─────────────────────────────────────────────────────────────────────────

main :: IO ()
main = do
  putStrLn "🔨 FranchiseChain — Compilando y serializando contratos Plutus..."
  putStrLn ""
  
  -- Crear directorio de salida
  createDirectoryIfMissing True "scripts/out"
  
  -- Serializar cada contrato
  putStrLn "📝 FranchiseToken.hs → franchise-token.plutus"
  writeFranchiseTokenScript "scripts/out" "franchise-token.plutus"
  
  putStrLn "📝 FranchiseOracle.hs → franchise-oracle.plutus"
  writeFranchiseOracleScript "scripts/out" "franchise-oracle.plutus"
  
  putStrLn "📝 FranchiseDividendDistributor.hs → franchise-dividend.plutus"
  writeFranchiseDividendScript "scripts/out" "franchise-dividend.plutus"
  
  putStrLn "📝 FranchiseSecondaryMarket.hs → franchise-market.plutus"
  writeFranchiseMarketScript "scripts/out" "franchise-market.plutus"
  
  putStrLn ""
  putStrLn "✅ Serialización completada:"
  putStrLn "   scripts/out/franchise-token.plutus"
  putStrLn "   scripts/out/franchise-oracle.plutus"
  putStrLn "   scripts/out/franchise-dividend.plutus"
  putStrLn "   scripts/out/franchise-market.plutus"
  putStrLn ""
  putStrLn "🎉 Listos para: bash scripts/setup_preprod_franchise.sh"
  putStrLn ""

-- ─────────────────────────────────────────────────────────────────────────
-- SERIALIZACIÓN: FranchiseToken
-- ─────────────────────────────────────────────────────────────────────────

writeFranchiseTokenScript :: FilePath -> FilePath -> IO ()
writeFranchiseTokenScript outDir filename = do
  let scriptFile = outDir </> filename
  
  -- Obtener el validator compilado
  let plutusScript = FranchiseToken.validator
  
  -- Convertir a formato Cardano API
  let plutusScriptShort = 
        PlutusScriptV2 $
        PlutusScript $
        SBS.toShort $
        LBS.toStrict $
        serialise plutusScript
  
  -- Escribir archivo
  case writeFileTextEnvelope scriptFile Nothing plutusScriptShort of
    Left err -> do
      putStrLn $ "❌ Error escribiendo " ++ scriptFile ++ ": " ++ displayError err
    Right () -> 
      putStrLn $ "   ✅ " ++ scriptFile

-- ─────────────────────────────────────────────────────────────────────────
-- SERIALIZACIÓN: FranchiseOracle
-- ─────────────────────────────────────────────────────────────────────────

writeFranchiseOracleScript :: FilePath -> FilePath -> IO ()
writeFranchiseOracleScript outDir filename = do
  let scriptFile = outDir </> filename
  
  let plutusScript = FranchiseOracle.oracleValidator
  
  let plutusScriptShort = 
        PlutusScriptV2 $
        PlutusScript $
        SBS.toShort $
        LBS.toStrict $
        serialise plutusScript
  
  case writeFileTextEnvelope scriptFile Nothing plutusScriptShort of
    Left err -> 
      putStrLn $ "❌ Error escribiendo " ++ scriptFile ++ ": " ++ displayError err
    Right () -> 
      putStrLn $ "   ✅ " ++ scriptFile

-- ─────────────────────────────────────────────────────────────────────────
-- SERIALIZACIÓN: FranchiseDividendDistributor
-- ─────────────────────────────────────────────────────────────────────────

writeFranchiseDividendScript :: FilePath -> FilePath -> IO ()
writeFranchiseDividendScript outDir filename = do
  let scriptFile = outDir </> filename
  
  let plutusScript = FranchiseDividendDistributor.validator
  
  let plutusScriptShort = 
        PlutusScriptV2 $
        PlutusScript $
        SBS.toShort $
        LBS.toStrict $
        serialise plutusScript
  
  case writeFileTextEnvelope scriptFile Nothing plutusScriptShort of
    Left err -> 
      putStrLn $ "❌ Error escribiendo " ++ scriptFile ++ ": " ++ displayError err
    Right () -> 
      putStrLn $ "   ✅ " ++ scriptFile

-- ─────────────────────────────────────────────────────────────────────────
-- SERIALIZACIÓN: FranchiseSecondaryMarket
-- ─────────────────────────────────────────────────────────────────────────

writeFranchiseMarketScript :: FilePath -> FilePath -> IO ()
writeFranchiseMarketScript outDir filename = do
  let scriptFile = outDir </> filename
  
  let plutusScript = FranchiseSecondaryMarket.validator
  
  let plutusScriptShort = 
        PlutusScriptV2 $
        PlutusScript $
        SBS.toShort $
        LBS.toStrict $
        serialise plutusScript
  
  case writeFileTextEnvelope scriptFile Nothing plutusScriptShort of
    Left err -> 
      putStrLn $ "❌ Error escribiendo " ++ scriptFile ++ ": " ++ displayError err
    Right () -> 
      putStrLn $ "   ✅ " ++ scriptFile

-- ─────────────────────────────────────────────────────────────────────────
-- UTILIDADES
-- ─────────────────────────────────────────────────────────────────────────

-- Helper para mostrar errores
displayError :: Error -> String
displayError (FileIOError _ e) = show e
displayError e = show e
