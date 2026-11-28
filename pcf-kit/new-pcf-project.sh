#!/usr/bin/env bash
# =====================================================================================
#  PCF Implementation Kit - new-pcf-project.sh
#
#  Gera um novo projeto PCF (pcfproj + cdsproj + Solution Dataverse) sem Power Platform CLI.
#  Equivalente a: pac pcf init + pac solution init + pac solution add-reference.
#  Projetado para rodar em GitHub Actions (ubuntu-latest), mas funciona em qualquer Linux/macOS.
#
#  Uso:
#    ./new-pcf-project.sh --publisher-name <nome> --namespace <ns> --solution-name <nome> [opções]
#
#  Obrigatórios:
#    --publisher-name         uniquename do publisher
#    --namespace              namespace do controle (ControlManifest)
#    --solution-name          UniqueName da Solution
#
#  Publisher novo (exigido somente se o publisher não existir):
#    --publisher-prefix       prefixo (2-8 chars minúsculos, começa com letra, não "mscrm")
#    --publisher-display-name nome amigável (padrão: publisher-name)
#    --option-value-prefix    10000-99999 (padrão: aleatório sem colisão no registro)
#    --publisher-description  descrição
#
#  Controle / Solution:
#    --control-name           constructor do controle (padrão: solution-name sanitizado)
#    --solution-display-name  (padrão: solution-name)
#    --solution-version       (padrão: 1.0.0.0)
#    --control-version        (padrão: 1.0.0)
#
#  Fonte de publishers:
#    --environment-url        URL do Dataverse; se informado, consulta/cria o publisher via Web API
#    --access-token           token Bearer (ou env DATAVERSE_TOKEN; senão usa "az account get-access-token")
#    --registry-path          registro local do kit (padrão: <dir do script>/publishers.json)
#
#  Saída:
#    --output-path            pasta destino (padrão: diretório atual)
#    --install-dependencies   executa npm install no controle
#    --force                  sobrescreve arquivos existentes
#    --dry-run                apenas mostra o que seria feito
#
#  Em GitHub Actions publica outputs em $GITHUB_OUTPUT e um resumo em $GITHUB_STEP_SUMMARY.
#  Dependências: bash 4+, node (pré-requisito do PCF), curl (somente com --environment-url).
# =====================================================================================
set -Eeuo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: '&' literal em ${var//a/b}

# --------------------------- Versões aprovadas pelo kit ------------------------------
KIT_PCF_MSBUILD_SDK="1.*"
KIT_SOLUTION_MSBUILD_SDK="1.*"
KIT_PCF_SCRIPTS="^1"
KIT_PCF_START="^1"
KIT_PCF_TYPES="^1.3.11"
KIT_TYPESCRIPT="^4.9.5"
KIT_NODE_TYPES="^18.19.31"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------------------------------- Logging ------------------------------------------
if [[ -t 1 ]]; then C_CYAN=$'\e[36m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_RED=$'\e[31m'; C_OFF=$'\e[0m'
else C_CYAN=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_OFF=""; fi
IN_GHA="${GITHUB_ACTIONS:-false}"

info()  { echo "${C_CYAN}==> $*${C_OFF}"; }
ok()    { echo "${C_GREEN}    $*${C_OFF}"; }
warn()  { if [[ "$IN_GHA" == "true" ]]; then echo "::warning::$*"; else echo "${C_YELLOW}AVISO: $*${C_OFF}" >&2; fi; }
die()   { if [[ "$IN_GHA" == "true" ]]; then echo "::error::$*"; else echo "${C_RED}ERRO: $*${C_OFF}" >&2; fi; exit 1; }
trap 'die "Falha inesperada na linha $LINENO (comando: $BASH_COMMAND)"' ERR

usage() { sed -n '2,45p' "$0" | sed 's/^#  \{0,1\}//'; exit "${1:-0}"; }

# --------------------------------- Parâmetros ----------------------------------------
PUBLISHER_NAME=""; NAMESPACE=""; SOLUTION_NAME=""
PUBLISHER_PREFIX=""; PUBLISHER_DISPLAY_NAME=""; OPTION_VALUE_PREFIX=""; PUBLISHER_DESCRIPTION=""
CONTROL_NAME=""; SOLUTION_DISPLAY_NAME=""; SOLUTION_VERSION="1.0.0.0"; CONTROL_VERSION="1.0.0"
ENVIRONMENT_URL=""; ACCESS_TOKEN="${DATAVERSE_TOKEN:-}"; REGISTRY_PATH="$SCRIPT_DIR/publishers.json"
OUTPUT_PATH="$(pwd)"; INSTALL_DEPS=false; FORCE=false; DRY_RUN=false

# Valor vazio é aceito e tratado como "não informado" (inputs opcionais de workflow_dispatch chegam como "").
need_value() { [[ $# -ge 2 && "${2:0:2}" != "--" ]] || die "O parâmetro $1 exige um valor."; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --publisher-name)         need_value "$@"; PUBLISHER_NAME="$2"; shift 2 ;;
    --namespace)              need_value "$@"; NAMESPACE="$2"; shift 2 ;;
    --solution-name)          need_value "$@"; SOLUTION_NAME="$2"; shift 2 ;;
    --publisher-prefix)       need_value "$@"; PUBLISHER_PREFIX="$2"; shift 2 ;;
    --publisher-display-name) need_value "$@"; PUBLISHER_DISPLAY_NAME="$2"; shift 2 ;;
    --option-value-prefix)    need_value "$@"; OPTION_VALUE_PREFIX="$2"; shift 2 ;;
    --publisher-description)  need_value "$@"; PUBLISHER_DESCRIPTION="$2"; shift 2 ;;
    --control-name)           need_value "$@"; CONTROL_NAME="$2"; shift 2 ;;
    --solution-display-name)  need_value "$@"; SOLUTION_DISPLAY_NAME="$2"; shift 2 ;;
    --solution-version)       need_value "$@"; SOLUTION_VERSION="$2"; shift 2 ;;
    --control-version)        need_value "$@"; CONTROL_VERSION="$2"; shift 2 ;;
    --environment-url)        need_value "$@"; ENVIRONMENT_URL="${2%/}"; shift 2 ;;
    --access-token)           need_value "$@"; ACCESS_TOKEN="$2"; shift 2 ;;
    --registry-path)          need_value "$@"; REGISTRY_PATH="$2"; shift 2 ;;
    --output-path)            need_value "$@"; OUTPUT_PATH="$2"; shift 2 ;;
    --install-dependencies)   INSTALL_DEPS=true; shift ;;
    --force)                  FORCE=true; shift ;;
    --dry-run)                DRY_RUN=true; shift ;;
    -h|--help)                usage 0 ;;
    *)                        die "Parâmetro desconhecido: $1 (use --help)" ;;
  esac
done

SOLUTION_VERSION="${SOLUTION_VERSION:-1.0.0.0}"; CONTROL_VERSION="${CONTROL_VERSION:-1.0.0}"
REGISTRY_PATH="${REGISTRY_PATH:-$SCRIPT_DIR/publishers.json}"; OUTPUT_PATH="${OUTPUT_PATH:-$(pwd)}"
[[ -n "$PUBLISHER_NAME" ]] || die "--publisher-name é obrigatório."
[[ -n "$NAMESPACE"      ]] || die "--namespace é obrigatório."
[[ -n "$SOLUTION_NAME"  ]] || die "--solution-name é obrigatório."

[[ "$PUBLISHER_NAME" =~ ^[A-Za-z_][A-Za-z0-9_]{0,63}$ ]]               || die "--publisher-name inválido: '$PUBLISHER_NAME' (letras, números e _)."
[[ "$NAMESPACE" =~ ^[A-Za-z][A-Za-z0-9]*(\.[A-Za-z][A-Za-z0-9]*)*$ ]]   || die "--namespace inválido: '$NAMESPACE'."
[[ "$SOLUTION_NAME" =~ ^[A-Za-z_][A-Za-z0-9_]{0,64}$ ]]                 || die "--solution-name inválido: '$SOLUTION_NAME'."
[[ -z "$PUBLISHER_PREFIX" || "$PUBLISHER_PREFIX" =~ ^[a-z][a-z0-9]{1,7}$ ]] || die "--publisher-prefix inválido: '$PUBLISHER_PREFIX' (2-8 chars minúsculos, começa com letra)."
[[ -z "$OPTION_VALUE_PREFIX" || ( "$OPTION_VALUE_PREFIX" =~ ^[0-9]{5}$ && "$OPTION_VALUE_PREFIX" -ge 10000 ) ]] || die "--option-value-prefix deve estar entre 10000 e 99999."
[[ -z "$CONTROL_NAME" || "$CONTROL_NAME" =~ ^[A-Za-z][A-Za-z0-9]*$ ]]   || die "--control-name inválido: '$CONTROL_NAME'."
[[ "$SOLUTION_VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+){0,2}$ ]]            || die "--solution-version inválida: '$SOLUTION_VERSION'."
[[ "$CONTROL_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]                    || die "--control-version inválida: '$CONTROL_VERSION'."

command -v node >/dev/null || die "node não encontrado no PATH (pré-requisito do PCF; use actions/setup-node)."
[[ -z "$ENVIRONMENT_URL" ]] || command -v curl >/dev/null || die "curl é necessário com --environment-url."

mkdir -p "$OUTPUT_PATH"
OUTPUT_PATH="$(cd "$OUTPUT_PATH" && pwd)"
REGISTRY_PATH="$(cd "$(dirname "$REGISTRY_PATH")" 2>/dev/null && pwd)/$(basename "$REGISTRY_PATH")" \
  || die "Diretório do registro de publishers não existe: $REGISTRY_PATH"

# ---------------------------------- Utilitários --------------------------------------
new_guid() {
  if command -v uuidgen >/dev/null; then uuidgen | tr 'A-Z' 'a-z'
  elif [[ -r /proc/sys/kernel/random/uuid ]]; then cat /proc/sys/kernel/random/uuid
  else node -e 'console.log(require("crypto").randomUUID())'; fi
}

xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; s="${s//\"/&quot;}"; s="${s//\'/&apos;}"
  printf '%s' "$s"
}

# Tokens __CHAVE__ substituídos nos templates
declare -A TOKENS=()
render() {   # lê o template do stdin e imprime com os tokens substituídos
  local content key
  content="$(cat)"
  for key in "${!TOKENS[@]}"; do
    content="${content//"__${key}__"/"${TOKENS[$key]}"}"
  done
  printf '%s\n' "$content"
}

GENERATED_FILES=()
write_file() {   # write_file <path>  (conteúdo via stdin, já renderizado)
  local path="$1" content
  content="$(cat)"
  if [[ -e "$path" && "$FORCE" != "true" ]]; then die "O arquivo '$path' já existe. Use --force para sobrescrever."; fi
  if [[ "$DRY_RUN" == "true" ]]; then echo "    [dry-run] criaria $path"; return; fi
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "$content" > "$path"
  GENERATED_FILES+=("$path")
}

# --------------------- Registro local de publishers (via node) -----------------------
registry_find() {   # registry_find <campo:uniqueName|prefix> <valor>  -> JSON ou vazio
  REG="$REGISTRY_PATH" FIELD="$1" VALUE="$2" node -e '
    const fs = require("fs"); const p = process.env.REG;
    if (!fs.existsSync(p)) process.exit(0);
    const raw = fs.readFileSync(p, "utf8").trim(); if (!raw) process.exit(0);
    const list = [].concat(JSON.parse(raw));
    const hit = list.find(x => String(x[process.env.FIELD] || "").toLowerCase() === process.env.VALUE.toLowerCase());
    if (hit) console.log(JSON.stringify(hit));'
}

registry_used_option_prefixes() {
  REG="$REGISTRY_PATH" node -e '
    const fs = require("fs"); const p = process.env.REG;
    if (!fs.existsSync(p)) process.exit(0);
    const raw = fs.readFileSync(p, "utf8").trim(); if (!raw) process.exit(0);
    [].concat(JSON.parse(raw)).forEach(x => console.log(x.optionValuePrefix));'
}

registry_upsert() {   # registry_upsert <publisher-json>
  if [[ "$DRY_RUN" == "true" ]]; then echo "    [dry-run] registraria o publisher em $REGISTRY_PATH"; return; fi
  REG="$REGISTRY_PATH" PUB="$1" node -e '
    const fs = require("fs"); const p = process.env.REG; const pub = JSON.parse(process.env.PUB);
    let list = [];
    if (fs.existsSync(p)) { const raw = fs.readFileSync(p, "utf8").trim(); if (raw) list = [].concat(JSON.parse(raw)); }
    list = list.filter(x => String(x.uniqueName).toLowerCase() !== pub.uniqueName.toLowerCase());
    list.push({ uniqueName: pub.uniqueName, friendlyName: pub.friendlyName, prefix: pub.prefix,
                optionValuePrefix: Number(pub.optionValuePrefix), description: pub.description || "" });
    list.sort((a, b) => a.uniqueName.localeCompare(b.uniqueName));
    fs.writeFileSync(p, JSON.stringify(list, null, 2) + "\n");'
}

json_get() {   # json_get <json> <campo>
  JSON="$1" F="$2" node -e 'const o = JSON.parse(process.env.JSON); const v = o[process.env.F]; process.stdout.write(v == null ? "" : String(v));'
}

# ------------------------------ Dataverse Web API ------------------------------------
get_token() {
  if [[ -n "$ACCESS_TOKEN" ]]; then return; fi
  command -v az >/dev/null || die "Informe --access-token / DATAVERSE_TOKEN, ou faça login com azure/login (Azure CLI)."
  ACCESS_TOKEN="$(az account get-access-token --resource "$ENVIRONMENT_URL" --query accessToken -o tsv)" \
    || die "Não foi possível obter token para $ENVIRONMENT_URL via Azure CLI."
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::add-mask::$ACCESS_TOKEN"
  return 0
}

dataverse_call() {   # dataverse_call <GET|POST> <relative-url> [body-json]
  local method="$1" rel="$2" body="${3:-}" tmp code
  get_token
  tmp="$(mktemp)"
  local args=(-sS -o "$tmp" -w '%{http_code}' -X "$method" "$ENVIRONMENT_URL/api/data/v9.2/$rel"
              -H "Authorization: Bearer $ACCESS_TOKEN" -H "Accept: application/json"
              -H "OData-MaxVersion: 4.0" -H "OData-Version: 4.0")
  if [[ -n "$body" ]]; then
    args+=(-H "Content-Type: application/json; charset=utf-8" -H "Prefer: return=representation" --data-binary "$body")
  fi
  code="$(curl "${args[@]}")" || { rm -f "$tmp"; die "Falha de rede ao chamar o Dataverse ($method $rel)."; }
  if [[ "$code" -lt 200 || "$code" -ge 300 ]]; then
    local err; err="$(cat "$tmp")"; rm -f "$tmp"
    die "Dataverse retornou HTTP $code em $method $rel: $err"
  fi
  cat "$tmp"; rm -f "$tmp"
}

dv_publisher_to_kit() {   # converte linha OData em JSON do kit (stdin)
  node -e '
    let s = ""; process.stdin.on("data", d => s += d).on("end", () => {
      const o = JSON.parse(s); const r = Array.isArray(o.value) ? o.value[0] : (o.value === undefined ? o : null);
      if (!r) return;
      console.log(JSON.stringify({ uniqueName: r.uniquename, friendlyName: r.friendlyname, prefix: r.customizationprefix,
        optionValuePrefix: Number(r.customizationoptionvalueprefix), description: r.description || "" }));
    });'
}

dataverse_find_publisher() {   # <campo dataverse> <valor>
  local safe="${2//\'/\'\'}" filter
  filter="$(node -e 'process.stdout.write(encodeURIComponent(process.argv[1]))' "$1 eq '$safe'")"
  dataverse_call GET "publishers?\$select=publisherid,uniquename,friendlyname,customizationprefix,customizationoptionvalueprefix,description&\$filter=$filter" \
    | dv_publisher_to_kit
}

dataverse_create_publisher() {   # <publisher-json do kit>
  local body
  body="$(PUB="$1" node -e '
    const p = JSON.parse(process.env.PUB);
    console.log(JSON.stringify({ uniquename: p.uniqueName, friendlyname: p.friendlyName, customizationprefix: p.prefix,
      customizationoptionvalueprefix: Number(p.optionValuePrefix), description: p.description }));')"
  if [[ "$DRY_RUN" == "true" ]]; then echo "    [dry-run] criaria o publisher no Dataverse: $body" >&2; echo "$1"; return; fi
  dataverse_call POST "publishers" "$body" | dv_publisher_to_kit
}

# =====================================================================================
#  1. Resolução do Publisher
# =====================================================================================
info "Resolvendo publisher '$PUBLISHER_NAME'..."
PUBLISHER_JSON=""; PUBLISHER_CREATED=false

if [[ -n "$ENVIRONMENT_URL" ]]; then
  PUBLISHER_SOURCE="Dataverse ($ENVIRONMENT_URL)"
  PUBLISHER_JSON="$(dataverse_find_publisher uniquename "$PUBLISHER_NAME")"
else
  PUBLISHER_SOURCE="registro do kit ($REGISTRY_PATH)"
  PUBLISHER_JSON="$(registry_find uniqueName "$PUBLISHER_NAME")"
fi

if [[ -n "$PUBLISHER_JSON" ]]; then
  ok "Publisher encontrado em $PUBLISHER_SOURCE: prefixo '$(json_get "$PUBLISHER_JSON" prefix)', option value prefix $(json_get "$PUBLISHER_JSON" optionValuePrefix)."
  existing_prefix="$(json_get "$PUBLISHER_JSON" prefix)"
  if [[ -n "$PUBLISHER_PREFIX" && "$PUBLISHER_PREFIX" != "$existing_prefix" ]]; then
    warn "O publisher já existe com o prefixo '$existing_prefix'. O --publisher-prefix '$PUBLISHER_PREFIX' será ignorado."
  fi
  if [[ -n "$ENVIRONMENT_URL" && -z "$(registry_find uniqueName "$PUBLISHER_NAME")" ]]; then
    registry_upsert "$PUBLISHER_JSON"   # sincroniza o registro local
  fi
else
  warn "Publisher '$PUBLISHER_NAME' não encontrado em $PUBLISHER_SOURCE."
  [[ -n "$PUBLISHER_PREFIX" ]] || die "O publisher '$PUBLISHER_NAME' não existe. Para criá-lo informe --publisher-prefix (e opcionalmente --publisher-display-name, --option-value-prefix, --publisher-description)."
  [[ "$PUBLISHER_PREFIX" != mscrm* ]] || die "O prefixo não pode começar com 'mscrm'."

  owner="$(registry_find prefix "$PUBLISHER_PREFIX")"
  if [[ -z "$owner" && -n "$ENVIRONMENT_URL" ]]; then owner="$(dataverse_find_publisher customizationprefix "$PUBLISHER_PREFIX")"; fi
  [[ -z "$owner" ]] || die "O prefixo '$PUBLISHER_PREFIX' já está em uso pelo publisher '$(json_get "$owner" uniqueName)'."

  used_prefixes=" $(registry_used_option_prefixes | tr '\n' ' ') "
  if [[ -z "$OPTION_VALUE_PREFIX" ]]; then
    while :; do
      OPTION_VALUE_PREFIX=$(( ( (RANDOM << 15) | RANDOM ) % 90000 + 10000 ))
      [[ "$used_prefixes" == *" $OPTION_VALUE_PREFIX "* ]] || break
    done
  elif [[ "$used_prefixes" == *" $OPTION_VALUE_PREFIX "* ]]; then
    warn "O option value prefix $OPTION_VALUE_PREFIX já é usado por outro publisher do registro."
  fi

  PUBLISHER_JSON="$(UN="$PUBLISHER_NAME" FN="${PUBLISHER_DISPLAY_NAME:-$PUBLISHER_NAME}" PX="$PUBLISHER_PREFIX" \
                    OV="$OPTION_VALUE_PREFIX" DS="${PUBLISHER_DESCRIPTION:-Publisher $PUBLISHER_NAME}" node -e '
    const e = process.env;
    console.log(JSON.stringify({ uniqueName: e.UN, friendlyName: e.FN, prefix: e.PX, optionValuePrefix: Number(e.OV), description: e.DS }));')"

  if [[ -n "$ENVIRONMENT_URL" ]]; then
    PUBLISHER_JSON="$(dataverse_create_publisher "$PUBLISHER_JSON")"
    ok "Publisher criado no Dataverse."
  fi
  registry_upsert "$PUBLISHER_JSON"
  PUBLISHER_CREATED=true
  ok "Publisher '$PUBLISHER_NAME' registrado no kit (prefixo '$PUBLISHER_PREFIX', option value prefix $OPTION_VALUE_PREFIX)."
fi

P_UNIQUE="$(json_get "$PUBLISHER_JSON" uniqueName)"
P_FRIENDLY="$(json_get "$PUBLISHER_JSON" friendlyName)"
P_PREFIX="$(json_get "$PUBLISHER_JSON" prefix)"
P_OPTION="$(json_get "$PUBLISHER_JSON" optionValuePrefix)"
P_DESC="$(json_get "$PUBLISHER_JSON" description)"

# =====================================================================================
#  2. Nomes, GUIDs e caminhos
# =====================================================================================
if [[ -z "$CONTROL_NAME" ]]; then
  CONTROL_NAME="${SOLUTION_NAME//[^A-Za-z0-9]/}Control"   # suffix: .pcfproj and .cdsproj names must differ
  [[ "$CONTROL_NAME" =~ ^[A-Za-z] ]] || CONTROL_NAME="Pcf$CONTROL_NAME"
fi
# NuGet restore fails with "Ambiguous project name" if <Control>.pcfproj and <Solution>.cdsproj share a name.
[[ "${CONTROL_NAME,,}" != "${SOLUTION_NAME,,}" ]] || die "--control-name não pode ser igual ao --solution-name ('$SOLUTION_NAME')."
SOLUTION_DISPLAY_NAME="${SOLUTION_DISPLAY_NAME:-$SOLUTION_NAME}"

PROJECT_ROOT="$OUTPUT_PATH/$SOLUTION_NAME"
CONTROL_ROOT="$PROJECT_ROOT/controls/$CONTROL_NAME"
CONTROL_SRC="$CONTROL_ROOT/$CONTROL_NAME"
SOLUTION_ROOT="$PROJECT_ROOT/solutions/$SOLUTION_NAME"
SOLUTION_OTHER="$SOLUTION_ROOT/src/Other"

if [[ -d "$PROJECT_ROOT" && -n "$(ls -A "$PROJECT_ROOT" 2>/dev/null)" && "$FORCE" != "true" ]]; then
  die "A pasta '$PROJECT_ROOT' já existe e não está vazia. Use --force para sobrescrever."
fi

PCF_GUID="$(new_guid)"; SOLUTION_GUID="$(new_guid)"
CONTROL_NAME_LOWER="$(tr 'A-Z' 'a-z' <<<"$CONTROL_NAME")"
NPM_NAME="$(sed -E 's/([a-z0-9])([A-Z])/\1-\2/g' <<<"$CONTROL_NAME" | tr 'A-Z' 'a-z')"

# Endereços do publisher (mesmo formato do export de Solutions)
ADDRESS_FIELDS=(City County Country Fax FreightTermsCode ImportSequenceNumber Latitude Line1 Line2 Line3
                Longitude Name PostalCode PostOfficeBox PrimaryContactName ShippingMethodCode StateOrProvince
                Telephone1 Telephone2 Telephone3 TimeZoneRuleVersionNumber UPSZone UTCOffset UTCConversionTimeZoneCode)
ADDRESSES=""
for n in 1 2; do
  ADDRESSES+="        <Address>"$'\n'"          <AddressNumber>$n</AddressNumber>"$'\n'"          <AddressTypeCode>1</AddressTypeCode>"$'\n'
  for f in "${ADDRESS_FIELDS[@]}"; do ADDRESSES+="          <$f xsi:nil=\"true\"></$f>"$'\n'; done
  ADDRESSES+="        </Address>"
  if [[ $n -eq 1 ]]; then ADDRESSES+=$'\n'; fi
done

TOKENS=(
  [CONTROL_NAME]="$CONTROL_NAME"
  [CONTROL_NAME_LOWER]="$CONTROL_NAME_LOWER"
  [NPM_NAME]="$NPM_NAME"
  [NAMESPACE]="$NAMESPACE"
  [CONTROL_VERSION]="$CONTROL_VERSION"
  [SOLUTION_NAME]="$SOLUTION_NAME"
  [SOLUTION_DISPLAY]="$(xml_escape "$SOLUTION_DISPLAY_NAME")"
  [SOLUTION_VERSION]="$SOLUTION_VERSION"
  [PUBLISHER_NAME]="$P_UNIQUE"
  [PUBLISHER_DISPLAY]="$(xml_escape "$P_FRIENDLY")"
  [PUBLISHER_DESC]="$(xml_escape "$P_DESC")"
  [PREFIX]="$P_PREFIX"
  [OPTION_PREFIX]="$P_OPTION"
  [PCF_GUID]="$PCF_GUID"
  [SOLUTION_GUID]="$SOLUTION_GUID"
  [PCF_SDK]="$KIT_PCF_MSBUILD_SDK"
  [SOLUTION_SDK]="$KIT_SOLUTION_MSBUILD_SDK"
  [PCF_SCRIPTS]="$KIT_PCF_SCRIPTS"
  [PCF_START]="$KIT_PCF_START"
  [PCF_TYPES]="$KIT_PCF_TYPES"
  [TYPESCRIPT]="$KIT_TYPESCRIPT"
  [NODE_TYPES]="$KIT_NODE_TYPES"
  [GENERATED_AT]="$(date '+%Y-%m-%d %H:%M')"
  [ADDRESSES]="$ADDRESSES"
)

info "Gerando projeto em '$PROJECT_ROOT'..."

# =====================================================================================
#  3. Projeto PCF
# =====================================================================================
render <<'EOF' | write_file "$CONTROL_ROOT/$CONTROL_NAME.pcfproj"
<?xml version="1.0" encoding="utf-8"?>
<Project ToolsVersion="15.0" DefaultTargets="Build" xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <PropertyGroup>
    <PowerAppsTargetsPath>$(MSBuildExtensionsPath)\Microsoft\VisualStudio\v$(VisualStudioVersion)\PowerApps</PowerAppsTargetsPath>
  </PropertyGroup>

  <Import Project="$(MSBuildExtensionsPath)\$(MSBuildToolsVersion)\Microsoft.Common.props" />
  <Import Project="$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Pcf.props" Condition="Exists('$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Pcf.props')" />

  <PropertyGroup>
    <Name>__CONTROL_NAME__</Name>
    <ProjectGuid>{__PCF_GUID__}</ProjectGuid>
    <OutputPath>$(MSBuildThisFileDirectory)out\controls</OutputPath>
  </PropertyGroup>

  <PropertyGroup>
    <TargetFrameworkVersion>v4.6.2</TargetFrameworkVersion>
    <TargetFramework>net462</TargetFramework>
    <RestoreProjectStyle>PackageReference</RestoreProjectStyle>
  </PropertyGroup>

  <ItemGroup>
    <PackageReference Include="Microsoft.PowerApps.MSBuild.Pcf" Version="__PCF_SDK__" />
    <PackageReference Include="Microsoft.NETFramework.ReferenceAssemblies" Version="1.0.0" PrivateAssets="All" />
  </ItemGroup>

  <ItemGroup>
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\.gitignore" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\bin\**" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\obj\**" />
    <ExcludeDirectories Include="$(OutputPath)\**" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\*.pcfproj" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\*.pcfproj.user" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\*.sln" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\node_modules\**" />
  </ItemGroup>

  <ItemGroup>
    <None Include="$(MSBuildThisFileDirectory)\**" Exclude="@(ExcludeDirectories)" />
  </ItemGroup>

  <Import Project="$(MSBuildToolsPath)\Microsoft.Common.targets" />
  <Import Project="$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Pcf.targets" Condition="Exists('$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Pcf.targets')" />
</Project>
EOF

render <<'EOF' | write_file "$CONTROL_ROOT/package.json"
{
  "name": "__NPM_NAME__",
  "version": "__CONTROL_VERSION__",
  "description": "PCF __NAMESPACE__.__CONTROL_NAME__ - gerado pelo PCF Implementation Kit",
  "private": true,
  "scripts": {
    "build": "pcf-scripts build",
    "clean": "pcf-scripts clean",
    "rebuild": "pcf-scripts rebuild",
    "start": "pcf-scripts start",
    "start:watch": "pcf-scripts start watch",
    "refreshTypes": "pcf-scripts refreshTypes"
  },
  "dependencies": {},
  "devDependencies": {
    "@types/node": "__NODE_TYPES__",
    "@types/powerapps-component-framework": "__PCF_TYPES__",
    "pcf-scripts": "__PCF_SCRIPTS__",
    "pcf-start": "__PCF_START__",
    "typescript": "__TYPESCRIPT__"
  }
}
EOF

render <<'EOF' | write_file "$CONTROL_ROOT/tsconfig.json"
{
  "extends": "./node_modules/pcf-scripts/tsconfig_base.json",
  "compilerOptions": {
    "typeRoots": ["node_modules/@types"]
  }
}
EOF

render <<'EOF' | write_file "$CONTROL_ROOT/pcfconfig.json"
{
  "outDir": "./out/controls",
  "skipBuildLinting": true
}
EOF

render <<'EOF' | write_file "$CONTROL_ROOT/.gitignore"
/node_modules
**/generated
/out
/bin
/obj
*.user
EOF

render <<'EOF' | write_file "$CONTROL_SRC/ControlManifest.Input.xml"
<?xml version="1.0" encoding="utf-8" ?>
<manifest>
  <control namespace="__NAMESPACE__"
           constructor="__CONTROL_NAME__"
           version="__CONTROL_VERSION__"
           display-name-key="__CONTROL_NAME__"
           description-key="__CONTROL_NAME__ (gerado pelo PCF Implementation Kit)"
           control-type="standard">

    <external-service-usage enabled="false">
    </external-service-usage>

    <property name="value"
              display-name-key="Value"
              description-key="Valor vinculado ao controle"
              of-type="SingleLine.Text"
              usage="bound"
              required="true" />

    <resources>
      <code path="index.ts" order="1" />
      <css path="css/__CONTROL_NAME__.css" order="1" />
    </resources>
  </control>
</manifest>
EOF

render <<'EOF' | write_file "$CONTROL_SRC/index.ts"
import { IInputs, IOutputs } from "./generated/ManifestTypes";

export class __CONTROL_NAME__ implements ComponentFramework.StandardControl<IInputs, IOutputs> {
    private _container!: HTMLDivElement;
    private _input!: HTMLInputElement;
    private _value: string | undefined;
    private _notifyOutputChanged!: () => void;

    private readonly _onChange = (): void => {
        this._value = this._input.value;
        this._notifyOutputChanged();
    };

    public init(
        context: ComponentFramework.Context<IInputs>,
        notifyOutputChanged: () => void,
        state: ComponentFramework.Dictionary,
        container: HTMLDivElement
    ): void {
        this._notifyOutputChanged = notifyOutputChanged;

        this._container = document.createElement("div");
        this._container.className = "__CONTROL_NAME_LOWER__-container";

        this._input = document.createElement("input");
        this._input.type = "text";
        this._input.className = "__CONTROL_NAME_LOWER__-input";
        this._input.addEventListener("change", this._onChange);

        this._container.appendChild(this._input);
        container.appendChild(this._container);
    }

    public updateView(context: ComponentFramework.Context<IInputs>): void {
        this._value = context.parameters.value.raw ?? "";
        this._input.value = this._value;
        this._input.disabled = context.mode.isControlDisabled;
    }

    public getOutputs(): IOutputs {
        return { value: this._value };
    }

    public destroy(): void {
        this._input.removeEventListener("change", this._onChange);
    }
}
EOF

render <<'EOF' | write_file "$CONTROL_SRC/css/$CONTROL_NAME.css"
.__CONTROL_NAME_LOWER__-container {
    width: 100%;
}

.__CONTROL_NAME_LOWER__-input {
    width: 100%;
    box-sizing: border-box;
    padding: 4px 8px;
}
EOF

# =====================================================================================
#  4. Solution Dataverse
# =====================================================================================
# Obs.: separadores "\" em ProjectReference são normalizados pelo MSBuild também em Linux.
render <<'EOF' | write_file "$SOLUTION_ROOT/$SOLUTION_NAME.cdsproj"
<?xml version="1.0" encoding="utf-8"?>
<Project ToolsVersion="15.0" DefaultTargets="Build" xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <PropertyGroup>
    <PowerAppsTargetsPath>$(MSBuildExtensionsPath)\Microsoft\VisualStudio\v$(VisualStudioVersion)\PowerApps</PowerAppsTargetsPath>
  </PropertyGroup>

  <Import Project="$(MSBuildExtensionsPath)\$(MSBuildToolsVersion)\Microsoft.Common.props" />
  <Import Project="$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Solution.props" Condition="Exists('$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Solution.props')" />

  <PropertyGroup>
    <ProjectGuid>__SOLUTION_GUID__</ProjectGuid>
    <TargetFrameworkVersion>v4.6.2</TargetFrameworkVersion>
    <TargetFramework>net462</TargetFramework>
    <RestoreProjectStyle>PackageReference</RestoreProjectStyle>
    <SolutionRootPath>src</SolutionRootPath>
  </PropertyGroup>

  <!--
    Tipo de pacote: por padrão Debug gera Unmanaged e Release gera Managed.
    Descomente para forçar: Managed | Unmanaged | Both
  -->
  <!--
  <PropertyGroup>
    <SolutionPackageType>Both</SolutionPackageType>
    <SolutionPackageEnableLocalization>false</SolutionPackageEnableLocalization>
  </PropertyGroup>
  -->

  <ItemGroup>
    <PackageReference Include="Microsoft.PowerApps.MSBuild.Solution" Version="__SOLUTION_SDK__" />
    <PackageReference Include="Microsoft.NETFramework.ReferenceAssemblies" Version="1.0.0" PrivateAssets="All" />
  </ItemGroup>

  <ItemGroup>
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\.gitignore" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\bin\**" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\obj\**" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\*.cdsproj" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\*.cdsproj.user" />
    <ExcludeDirectories Include="$(MSBuildThisFileDirectory)\*.sln" />
  </ItemGroup>

  <ItemGroup>
    <None Include="$(MSBuildThisFileDirectory)\**" Exclude="@(ExcludeDirectories)" />
    <Content Include="$(SolutionPackageZipFilePath)">
      <Link>package\%(Filename)%(Extension)</Link>
    </Content>
  </ItemGroup>

  <!-- Equivalente a: pac solution add-reference -->
  <ItemGroup>
    <ProjectReference Include="..\..\controls\__CONTROL_NAME__\__CONTROL_NAME__.pcfproj">
      <Project>{__PCF_GUID__}</Project>
      <Name>__CONTROL_NAME__</Name>
    </ProjectReference>
  </ItemGroup>

  <Import Project="$(MSBuildToolsPath)\Microsoft.Common.targets" />
  <Import Project="$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Solution.targets" Condition="Exists('$(PowerAppsTargetsPath)\Microsoft.PowerApps.VisualStudio.Solution.targets')" />
</Project>
EOF

render <<'EOF' | write_file "$SOLUTION_OTHER/Solution.xml"
<?xml version="1.0" encoding="utf-8"?>
<ImportExportXml version="9.2.0.0" SolutionPackageVersion="9.2" languagecode="1033" generatedBy="CrmLive" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <SolutionManifest>
    <UniqueName>__SOLUTION_NAME__</UniqueName>
    <LocalizedNames>
      <LocalizedName description="__SOLUTION_DISPLAY__" languagecode="1033" />
    </LocalizedNames>
    <Descriptions />
    <Version>__SOLUTION_VERSION__</Version>
    <Managed>2</Managed>
    <Publisher>
      <UniqueName>__PUBLISHER_NAME__</UniqueName>
      <LocalizedNames>
        <LocalizedName description="__PUBLISHER_DISPLAY__" languagecode="1033" />
      </LocalizedNames>
      <Descriptions>
        <Description description="__PUBLISHER_DESC__" languagecode="1033" />
      </Descriptions>
      <EMailAddress xsi:nil="true"></EMailAddress>
      <SupportingWebsiteUrl xsi:nil="true"></SupportingWebsiteUrl>
      <CustomizationPrefix>__PREFIX__</CustomizationPrefix>
      <CustomizationOptionValuePrefix>__OPTION_PREFIX__</CustomizationOptionValuePrefix>
      <Addresses>
__ADDRESSES__
      </Addresses>
    </Publisher>
    <RootComponents />
    <MissingDependencies />
  </SolutionManifest>
</ImportExportXml>
EOF

render <<'EOF' | write_file "$SOLUTION_OTHER/Customizations.xml"
<?xml version="1.0" encoding="utf-8"?>
<ImportExportXml xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" OrganizationVersion="9.2.0.0" OrganizationSchemaType="Standard" CRMServerServiceabilityVersion="9.2.0.0">
  <Entities />
  <Roles />
  <Workflows />
  <FieldSecurityProfiles />
  <Templates />
  <EntityMaps />
  <EntityRelationships />
  <OrganizationSettings />
  <optionsets />
  <CustomControls />
  <EntityDataProviders />
  <Languages>
    <Language>1033</Language>
  </Languages>
</ImportExportXml>
EOF

render <<'EOF' | write_file "$SOLUTION_OTHER/Relationships.xml"
<?xml version="1.0" encoding="utf-8"?>
<EntityRelationships xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" />
EOF

render <<'EOF' | write_file "$SOLUTION_ROOT/.gitignore"
/bin
/obj
*.user
EOF

# =====================================================================================
#  5. Raiz do projeto
# =====================================================================================
render <<'EOF' | write_file "$PROJECT_ROOT/build.sh"
#!/usr/bin/env bash
# Build do projeto __SOLUTION_NAME__ sem Power Platform CLI.
# Uso: ./build.sh [Debug|Release]   ->  solutions/__SOLUTION_NAME__/bin/<Configuration>/__SOLUTION_NAME__.zip
set -Eeuo pipefail
CONFIGURATION="${1:-Release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

( cd "$ROOT/controls/__CONTROL_NAME__" && if [[ -f package-lock.json ]]; then npm ci; else npm install; fi )
dotnet build "$ROOT/solutions/__SOLUTION_NAME__/__SOLUTION_NAME__.cdsproj" -c "$CONFIGURATION"

ls -l "$ROOT/solutions/__SOLUTION_NAME__/bin/$CONFIGURATION/"*.zip
EOF

render <<'EOF' | write_file "$PROJECT_ROOT/README.md"
# __SOLUTION_NAME__

Projeto PCF gerado pelo **PCF Implementation Kit** em __GENERATED_AT__ (sem Power Platform CLI).

| Item | Valor |
|---|---|
| Controle | `__NAMESPACE__.__CONTROL_NAME__` (v__CONTROL_VERSION__) |
| Solution | `__SOLUTION_NAME__` (v__SOLUTION_VERSION__) |
| Publisher | `__PUBLISHER_NAME__` |
| Prefixo | `__PREFIX__` |
| Option value prefix | `__OPTION_PREFIX__` |
| ProjectGuid PCF | `__PCF_GUID__` |
| ProjectGuid Solution | `__SOLUTION_GUID__` |

## Build

```bash
./build.sh Release   # Managed
./build.sh Debug     # Unmanaged
```

Ou manualmente:

```bash
cd controls/__CONTROL_NAME__ && npm install && npm run build
cd ../../solutions/__SOLUTION_NAME__ && dotnet build -c Release
```

Saída: `solutions/__SOLUTION_NAME__/bin/<Configuration>/__SOLUTION_NAME__.zip`

## Deploy

Importe o `.zip` em make.powerapps.com > Solutions > Import, ou via Power Platform Build Tools /
Pipelines / GitHub Actions. Ao publicar nova versão, incremente `version` no
`ControlManifest.Input.xml` e `<Version>` no `Solution.xml`.
EOF

render <<'EOF' | write_file "$PROJECT_ROOT/.gitignore"
node_modules/
**/generated/
**/out/
**/bin/
**/obj/
*.user
EOF

[[ "$DRY_RUN" == "true" ]] || chmod +x "$PROJECT_ROOT/build.sh"

# Validação: todos os XML gerados devem ser bem formados
if [[ "$DRY_RUN" != "true" ]] && command -v python3 >/dev/null; then
  for f in "${GENERATED_FILES[@]}"; do
    case "$f" in
      *.xml|*.pcfproj|*.cdsproj)
        python3 -c 'import sys, xml.dom.minidom as m; m.parse(sys.argv[1])' "$f" 2>/dev/null \
          || die "XML inválido gerado em '$f'." ;;
    esac
  done
fi

# =====================================================================================
#  6. Dependências (opcional)
# =====================================================================================
if [[ "$INSTALL_DEPS" == "true" && "$DRY_RUN" != "true" ]]; then
  if command -v npm >/dev/null; then
    info "Executando npm install..."
    ( cd "$CONTROL_ROOT" && npm install --no-audit --no-fund )
  else
    warn "npm não encontrado no PATH; pulei a instalação de dependências."
  fi
fi

# =====================================================================================
#  7. Resumo + outputs para GitHub Actions
# =====================================================================================
echo
ok "Projeto PCF gerado com sucesso"
cat <<EOF
    ProjectPath       : $PROJECT_ROOT
    Control           : $NAMESPACE.$CONTROL_NAME
    Solution          : $SOLUTION_NAME
    Publisher         : $P_UNIQUE
    PublisherPrefix   : $P_PREFIX
    OptionValuePrefix : $P_OPTION
    PublisherCreated  : $PUBLISHER_CREATED
    PublisherSource   : $PUBLISHER_SOURCE
    PcfProjectGuid    : $PCF_GUID
    SolutionGuid      : $SOLUTION_GUID
EOF

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "project_path=$PROJECT_ROOT"
    echo "control_name=$CONTROL_NAME"
    echo "solution_name=$SOLUTION_NAME"
    echo "cdsproj_path=$SOLUTION_ROOT/$SOLUTION_NAME.cdsproj"
    echo "control_path=$CONTROL_ROOT"
    echo "publisher_name=$P_UNIQUE"
    echo "publisher_prefix=$P_PREFIX"
    echo "publisher_created=$PUBLISHER_CREATED"
    echo "registry_path=$REGISTRY_PATH"
  } >> "$GITHUB_OUTPUT"
fi

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  cat >> "$GITHUB_STEP_SUMMARY" <<EOF
### Novo projeto PCF gerado

| Item | Valor |
|---|---|
| Controle | \`$NAMESPACE.$CONTROL_NAME\` |
| Solution | \`$SOLUTION_NAME\` |
| Publisher | \`$P_UNIQUE\` (prefixo \`$P_PREFIX\`, option value prefix $P_OPTION) |
| Publisher criado | $PUBLISHER_CREATED |
| Origem do publisher | $PUBLISHER_SOURCE |
EOF
fi
