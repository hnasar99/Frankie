# 📁 ESTRUCTURA EXACTA PARA GITHUB

## Cómo copiar los archivos a tu repo

```bash
cd tu-franchisechain-repo

# Crear estructura de carpetas
mkdir -p src test app datums redeemers scripts/out

# Copiar smart contracts a src/
cp FranchiseToken.hs src/
cp FranchiseOracle.hs src/
cp FranchiseDividendDistributor.hs src/
cp FranchiseSecondaryMarket.hs src/

# Copiar tests a test/
cp Tests.hs test/

# Copiar app/
cp Deploy.hs app/

# Copiar config files a root
cp FranchiseChain.cabal .
cp cabal.project .

# Copiar datums a datums/
cp 01_franchise_token_init.json datums/
cp 02_franchise_oracle_init.json datums/
cp 03_franchise_dividend_distributor_init.json datums/
cp 04_franchise_secondary_market_init.json datums/

# Copiar redeemers a redeemers/
cp REDEEMERS_FRANCHISECHAIN.json redeemers/

# Copiar scripts a scripts/
cp setup_preprod_franchise.sh scripts/
cp demo_franchise.sh scripts/

# Copiar docs a root
cp README.md .
cp FRANCHISECHAIN_BUILDATHON.md .
cp REFERENCIA_FRANCHISECHAIN.md .
cp INTEGRACION_FINAL_BUILDATHON.md .
cp RESUMEN_FINAL_HOY.md .
```

---

## ESTRUCTURA FINAL EN GITHUB

```
franchisechain/
├── README.md                              ← PRIMERO que ve la gente
├── FRANCHISECHAIN_BUILDATHON.md          ← Estrategia + mercado
├── REFERENCIA_FRANCHISECHAIN.md          ← Tipos JSON + validaciones
├── INTEGRACION_FINAL_BUILDATHON.md       ← Ambos proyectos
├── RESUMEN_FINAL_HOY.md                  ← Resumen ejecutivo
│
├── src/                                   ← Smart contracts
│   ├── FranchiseToken.hs                 ✅
│   ├── FranchiseOracle.hs                ✅
│   ├── FranchiseDividendDistributor.hs   ✅
│   └── FranchiseSecondaryMarket.hs       ✅
│
├── test/
│   └── Tests.hs                          ✅ (30 tests)
│
├── app/
│   └── Deploy.hs                         ✅ (serializar .plutus)
│
├── datums/
│   ├── 01_franchise_token_init.json      ✅
│   ├── 02_franchise_oracle_init.json     ✅
│   ├── 03_franchise_dividend_distributor_init.json ✅
│   └── 04_franchise_secondary_market_init.json ✅
│
├── redeemers/
│   └── REDEEMERS_FRANCHISECHAIN.json     ✅ (6 redeemers)
│
├── scripts/
│   ├── setup_preprod_franchise.sh        ✅ (deploy)
│   ├── demo_franchise.sh                 ✅ (demo)
│   └── out/                              ← Se genera en runtime
│       ├── franchise-token.plutus        (generado por Deploy.hs)
│       ├── franchise-oracle.plutus       (generado por Deploy.hs)
│       ├── franchise-dividend.plutus     (generado por Deploy.hs)
│       └── franchise-market.plutus       (generado por Deploy.hs)
│
├── FranchiseChain.cabal                  ✅
├── cabal.project                         ✅
│
└── .gitignore                            ← CREAR (ver abajo)
```

---

## .gitignore (Crear)

```
# Artifacts
dist/
dist-newstyle/
.ghc.environment.*
*.o
*.hi
*.dyn_o
*.dyn_hi

# Cabal
cabal.project.local
cabal.project.local~

# IDE
.vscode/
.idea/
*.swp
*.swo
*~

# OS
.DS_Store
Thumbs.db

# Generated files
scripts/out/*.plutus
tmp/
*.signed
*.body
```

---

## PARA SUBIR A GITHUB

```bash
# 1. Crear repo en GitHub
# https://github.com/new
# Nombre: franchisechain

# 2. Clonar localmente
git clone https://github.com/tu-usuario/franchisechain.git
cd franchisechain

# 3. Crear estructura
mkdir -p src test app datums redeemers scripts

# 4. Copiar TODOS los archivos según estructura arriba

# 5. Crear .gitignore (ver contenido arriba)
# cat > .gitignore << 'EOF'
# ... contenido de .gitignore
# EOF

# 6. Commit
git add -A
git commit -m "Initial commit: FranchiseChain complete for Buildathon"

# 7. Push
git push origin main
```

---

## CHECKLIST FINAL ANTES DE SUBIR

```
✅ README.md existe y es el primero
✅ Todas las docs (.md) están en root
✅ src/ tiene 4 contratos .hs
✅ test/ tiene Tests.hs
✅ app/ tiene Deploy.hs
✅ datums/ tiene 4 JSON
✅ redeemers/ tiene REDEEMERS_FRANCHISECHAIN.json
✅ scripts/ tiene setup_preprod_franchise.sh y demo_franchise.sh
✅ FranchiseChain.cabal con libraries + test + executable
✅ cabal.project con dependencias
✅ .gitignore creado
✅ NO están los .plutus generados (se generan en runtime)
```

---

## COMANDOS PARA EL SÁBADO

```bash
# 1. Clonar desde GitHub
git clone https://github.com/tu-usuario/franchisechain.git
cd franchisechain

# 2. Compilar
cabal update
cabal build franchisechain

# 3. Testear
cabal test
# Resultado esperado: ✅ 30/30 tests passed

# 4. Serializar contratos
cabal run franchisechain-deploy
# Genera: scripts/out/*.plutus

# 5. Deploy en Preprod
bash scripts/setup_preprod_franchise.sh
# Genera PKHs, deploya contratos, da direcciones

# 6. Demo en vivo
bash scripts/demo_franchise.sh
# Simula mes completo de dividendos

# 7. Pitchear y ganar 🏆
```

---

## SUMMARY

**Tienes TODO en /outputs/ para copiar:**
- ✅ 4 smart contracts Plutus
- ✅ 6 JSON (datums + redeemers)
- ✅ 30 tests unitarios
- ✅ 2 scripts deploy + demo
- ✅ 1 deployment script
- ✅ 5 documentos estratégicos
- ✅ 2 cabal files

**Total: 21 archivos listos para GitHub**

**Siguiente paso: Copiar a tu repo, hacer commit, push, y el sábado compilas y ganas 🏆**

---

*Guía preparada para Buildathon Cardano + Pyth Network*
*Buenos Aires, Marzo 2026*
