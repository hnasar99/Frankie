#!/usr/bin/env bash
# =============================================================================
# FranchiseChain — Setup Completo en Cardano Preprod
# Adaptado de setup_preprod.sh de SolarChain para franquicias
# =============================================================================
# Uso:
#   chmod +x scripts/setup_preprod_franchise.sh
#   bash scripts/setup_preprod_franchise.sh
#
# Requiere:
#   - cardano-cli instalado
#   - cardano-address instalado
#   - Wallet con fondos en Preprod (testnet faucet)
#   - Nodo Cardano corriendo o BLOCKFROST_API_KEY configurado
# =============================================================================

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

log()     { echo -e "${CYAN}[$(date +%H:%M:%S)]${NC} $1"; }
success() { echo -e "${GREEN}✅ $1${NC}"; }
warn()    { echo -e "${YELLOW}⚠️  $1${NC}"; }
error()   { echo -e "${RED}❌ $1${NC}"; exit 1; }
header()  { echo -e "\n${BOLD}${CYAN}═══════════════════════════════════════════${NC}"; \
            echo -e "${BOLD}${CYAN}  $1${NC}"; \
            echo -e "${BOLD}${CYAN}═══════════════════════════════════════════${NC}\n"; }

# ── Configuración ──────────────────────────────────────────────────────────
TESTNET_MAGIC=1
SCRIPTS_DIR="scripts/out"
DATUMS_DIR="datums"
KEYS_DIR="keys"
WORK_DIR="tmp"

mkdir -p "$KEYS_DIR" "$WORK_DIR" "$SCRIPTS_DIR"

# ── Paso 0: Verificar tools ────────────────────────────────────────────────
header "Paso 0: Verificar dependencias"

command -v cardano-cli  &>/dev/null || error "cardano-cli no encontrado"
command -v jq           &>/dev/null || error "jq no encontrado"

CARDANO_CLI_VER=$(cardano-cli --version | head -1)
success "cardano-cli: $CARDANO_CLI_VER"

# ── Paso 1: Generar claves ────────────────────────────────────────────────
header "Paso 1: Generar claves (Owner, Relayer, Inversores)"

generate_key() {
  local NAME=$1
  local DIR="$KEYS_DIR/$NAME"
  mkdir -p "$DIR"

  if [ -f "$DIR/payment.skey" ]; then
    warn "$NAME: claves ya existen, reutilizando"
  else
    cardano-cli address key-gen \
      --verification-key-file "$DIR/payment.vkey" \
      --signing-key-file       "$DIR/payment.skey"
    log "$NAME: claves generadas"
  fi

  cardano-cli address build \
    --payment-verification-key-file "$DIR/payment.vkey" \
    --testnet-magic $TESTNET_MAGIC \
    --out-file "$DIR/payment.addr"

  local PKH
  PKH=$(cardano-cli address key-hash \
    --payment-verification-key-file "$DIR/payment.vkey")

  echo "$PKH" > "$DIR/payment.pkh"
  success "$NAME → PKH: $PKH"
}

generate_key "owner"
generate_key "relayer"
generate_key "inversor_1"
generate_key "inversor_2"
generate_key "inversor_3"
generate_key "inversor_4"
generate_key "inversor_5"

# ── Paso 2: Leer PKHs ──────────────────────────────────────────────────────
header "Paso 2: Cargar PubKeyHashes"

OWNER_PKH=$(cat "$KEYS_DIR/owner/payment.pkh")
RELAYER_PKH=$(cat "$KEYS_DIR/relayer/payment.pkh")
INVERSOR_1_PKH=$(cat "$KEYS_DIR/inversor_1/payment.pkh")

log "Owner PKH:      $OWNER_PKH"
log "Relayer PKH:    $RELAYER_PKH"
log "Inversor1 PKH:  $INVERSOR_1_PKH"

# ── Paso 3: Inyectar PKHs en datums ───────────────────────────────────────
header "Paso 3: Preparar datums con PKHs reales"

inject_pkh() {
  local TEMPLATE=$1
  local OUTPUT=$2

  sed \
    -e "s/OWNER_PUBKEY_HASH_HEX_AQUI/$OWNER_PKH/g"     \
    -e "s/RELAYER_PUBKEY_HASH_HEX_AQUI/$RELAYER_PKH/g"  \
    -e "s/FEE_RECIPIENT_PUBKEY_HASH_HEX_AQUI/$OWNER_PKH/g" \
    -e "s/INVERSOR_1_PUBKEY_HASH_HEX/$INVERSOR_1_PKH/g"   \
    "$TEMPLATE" > "$OUTPUT"

  success "Datum preparado: $OUTPUT"
}

inject_pkh "$DATUMS_DIR/01_franchise_token_init.json"       "$WORK_DIR/datum_franchise_token.json"
inject_pkh "$DATUMS_DIR/02_franchise_oracle_init.json"     "$WORK_DIR/datum_franchise_oracle.json"
inject_pkh "$DATUMS_DIR/03_franchise_dividend_distributor_init.json" "$WORK_DIR/datum_franchise_dividend.json"
inject_pkh "$DATUMS_DIR/04_franchise_secondary_market_init.json"  "$WORK_DIR/datum_franchise_market.json"

# Hash de cada datum
for DATUM in franchise_token franchise_oracle franchise_dividend franchise_market; do
  HASH=$(cardano-cli transaction hash-script-data \
    --script-data-file "$WORK_DIR/datum_${DATUM}.json")
  echo "$HASH" > "$WORK_DIR/hash_${DATUM}.txt"
  success "Hash datum $DATUM: $HASH"
done

# ── Paso 4: Compilar y serializar contratos ───────────────────────────────
header "Paso 4: Compilar contratos Plutus"

if [ ! -f "$SCRIPTS_DIR/franchise-token.plutus" ]; then
  log "Corriendo cabal build franchisechain..."
  cabal build franchisechain 2>&1 | tail -20
  
  log "Corriendo cabal run para serializar..."
  cabal run franchisechain-deploy 2>&1 | tail -20
  
  success "Contratos serializados en $SCRIPTS_DIR/"
else
  warn "Archivos .plutus ya existen, reutilizando"
fi

# Calcular direcciones de los scripts
for CONTRACT in "franchise-token" "franchise-oracle" "franchise-dividend" "franchise-market"; do
  ADDR=$(cardano-cli address build \
    --payment-script-file "$SCRIPTS_DIR/${CONTRACT}.plutus" \
    --testnet-magic $TESTNET_MAGIC)
  echo "$ADDR" > "$WORK_DIR/addr_${CONTRACT}.txt"
  success "Addr $CONTRACT: $(echo $ADDR | cut -c1-50)..."
done

FRANCHISE_TOKEN_ADDR=$(cat "$WORK_DIR/addr_franchise-token.txt")
ORACLE_ADDR=$(cat "$WORK_DIR/addr_franchise-oracle.txt")
DIVIDEND_ADDR=$(cat "$WORK_DIR/addr_franchise-dividend.txt")
MARKET_ADDR=$(cat "$WORK_DIR/addr_franchise-market.txt")

# ── Paso 5: Check balance ──────────────────────────────────────────────────
header "Paso 5: Verificar fondos (owner wallet)"

OWNER_ADDR=$(cat "$KEYS_DIR/owner/payment.addr")

echo "Owner address: $OWNER_ADDR"
echo ""
echo "  Para fondear la wallet, ir a:"
echo "  https://docs.cardano.org/cardano-testnet/tools/faucet"
echo "  Network: Preprod | Pegar la address de arriba"
echo ""

if [ -S "${CARDANO_NODE_SOCKET_PATH:-/dev/null}" ]; then
  cardano-cli query utxo \
    --address "$OWNER_ADDR" \
    --testnet-magic $TESTNET_MAGIC
else
  warn "Node socket no disponible. Verificar fondos en:"
  warn "https://preprod.cardanoscan.io/address/$OWNER_ADDR"
fi

# ── Paso 6: Deploy FranchiseToken ──────────────────────────────────────────
header "Paso 6: Deploy FranchiseToken"

if [ -S "${CARDANO_NODE_SOCKET_PATH:-/dev/null}" ]; then
  cardano-cli query utxo \
    --address "$OWNER_ADDR" \
    --testnet-magic $TESTNET_MAGIC \
    --out-file "$WORK_DIR/utxo_owner.json"

  TX_IN=$(jq -r 'to_entries[0] | "\(.key)"' "$WORK_DIR/utxo_owner.json")
  log "Usando UTXO: $TX_IN"
else
  warn "Sin nodo: mostrando comando de referencia."
  TX_IN="<TX_HASH>#0"
fi

DATUM_HASH=$(cat "$WORK_DIR/hash_franchise_token.txt")

echo ""
echo "  Comando para deployar FranchiseToken:"
echo ""
echo "  cardano-cli transaction build \\"
echo "    --testnet-magic $TESTNET_MAGIC \\"
echo "    --tx-in $TX_IN \\"
echo "    --tx-out \"$FRANCHISE_TOKEN_ADDR+5000000\" \\"
echo "    --tx-out-datum-hash $DATUM_HASH \\"
echo "    --change-address $OWNER_ADDR \\"
echo "    --out-file $WORK_DIR/tx_franchise_token.body"
echo ""

# Auto-ejecutar si hay nodo
if [ -S "${CARDANO_NODE_SOCKET_PATH:-/dev/null}" ] && [ "$TX_IN" != "<TX_HASH>#0" ]; then
  cardano-cli transaction build \
    --testnet-magic $TESTNET_MAGIC \
    --tx-in "$TX_IN" \
    --tx-out "$FRANCHISE_TOKEN_ADDR+5000000" \
    --tx-out-datum-hash "$DATUM_HASH" \
    --change-address "$OWNER_ADDR" \
    --out-file "$WORK_DIR/tx_franchise_token.body"

  cardano-cli transaction sign \
    --signing-key-file "$KEYS_DIR/owner/payment.skey" \
    --testnet-magic $TESTNET_MAGIC \
    --tx-body-file "$WORK_DIR/tx_franchise_token.body" \
    --out-file "$WORK_DIR/tx_franchise_token.signed"

  cardano-cli transaction submit \
    --testnet-magic $TESTNET_MAGIC \
    --tx-file "$WORK_DIR/tx_franchise_token.signed"

  TX_ID=$(cardano-cli transaction txid --tx-file "$WORK_DIR/tx_franchise_token.signed")
  success "FranchiseToken deployed! TX: $TX_ID"
  success "Ver en: https://preprod.cardanoscan.io/transaction/$TX_ID"
fi

# ── Paso 7: Resumen final ──────────────────────────────────────────────────
header "Resumen — Contratos Deployados"

echo ""
echo "  ┌──────────────────────────────────────────────────┐"
echo "  │  FRANCHISECHAIN — PREPROD DEPLOYMENT            │"
echo "  ├──────────────────────────────────────────────────┤"
echo "  │  FranchiseToken     │ $(echo "$FRANCHISE_TOKEN_ADDR" | cut -c1-35)..  │"
echo "  │  FranchiseOracle    │ $(echo "$ORACLE_ADDR" | cut -c1-35)..  │"
echo "  │  DividendDist       │ $(echo "$DIVIDEND_ADDR" | cut -c1-35)..  │"
echo "  │  SecondaryMarket    │ $(echo "$MARKET_ADDR" | cut -c1-35)..  │"
echo "  └──────────────────────────────────────────────────┘"
echo ""
echo "  Owner PKH:    $OWNER_PKH"
echo "  Relayer PKH:  $RELAYER_PKH"
echo ""
echo "  Inversores:"
for I in 1 2 3 4 5; do
  PKH=$(cat "$KEYS_DIR/inversor_$I/payment.pkh")
  echo "    inversor_$I: $PKH"
done
echo ""

echo -e "${BOLD}${GREEN}"
echo "  ╔═════════════════════════════════════════╗"
echo "  ║  FranchiseChain Setup Completado       ║"
echo "  ║  Próximo: bash scripts/demo_franchise.sh║"
echo "  ╚═════════════════════════════════════════╝"
echo -e "${NC}"
