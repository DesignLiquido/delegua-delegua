#!/usr/bin/env bash
# Compila o `deldel` para cada alvo, com `zig cc`, e grava os arquivos de publicação em binarios/.
# Precisa do delegua-llvm, do zig e, para os alvos Linux e macOS, de perl, make e curl: o OpenSSL
# é compilado do código-fonte e ligado estaticamente. No Windows, o módulo criptografia usa a CNG.
#
# Uso: ferramentas/compilar-binarios.sh
# Variáveis:
#   ILC             compilador (padrão: delegua-llvm)
#   ALVOS           lista separada por espaços (padrão: todos)
#   CACHE_OPENSSL   onde guardar o OpenSSL compilado (padrão: .cache-openssl)
set -euo pipefail

raiz="$(cd "$(dirname "$0")/.." && pwd)"
ILC="${ILC:-delegua-llvm}"
ALVOS="${ALVOS:-linux-amd64 linux-arm64 darwin-amd64 darwin-arm64 windows-amd64 windows-arm64}"
CACHE_OPENSSL="${CACHE_OPENSSL:-$raiz/.cache-openssl}"
saida="$raiz/binarios"
trabalho="$(mktemp -d)"
trap 'rm -rf "$trabalho"' EXIT

# Versão de suporte longo. SHA-256 conforme https://github.com/openssl/openssl/releases
VERSAO_OPENSSL=3.5.10
SHA256_OPENSSL=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03

baixar_openssl() {
    local arquivo="$trabalho/openssl.tar.gz"
    [ -f "$arquivo" ] && return
    curl -sSfL "https://github.com/openssl/openssl/releases/download/openssl-$VERSAO_OPENSSL/openssl-$VERSAO_OPENSSL.tar.gz" -o "$arquivo.parcial"
    echo "$SHA256_OPENSSL  $arquivo.parcial" | sha256sum -c -
    mv "$arquivo.parcial" "$arquivo"
}

# Compila o OpenSSL (só as bibliotecas estáticas) em $CACHE_OPENSSL/<versão>-<alvo>.
compilar_openssl() {
    local alvo="$1" triplo configuracao destino="$CACHE_OPENSSL/$VERSAO_OPENSSL-$1"
    [ -f "$destino/completo" ] && return
    case "$alvo" in
        linux-amd64) triplo=x86_64-linux-gnu configuracao=linux-x86_64 ;;
        linux-arm64) triplo=aarch64-linux-gnu configuracao=linux-aarch64 ;;
        darwin-amd64) triplo=x86_64-macos configuracao=darwin64-x86_64-cc ;;
        darwin-arm64) triplo=aarch64-macos configuracao=darwin64-arm64-cc ;;
        *) echo "$alvo: alvo sem configuração do OpenSSL" >&2; exit 1 ;;
    esac

    baixar_openssl
    local fontes="$trabalho/openssl-$alvo"
    mkdir -p "$fontes"
    tar -xzf "$trabalho/openssl.tar.gz" -C "$fontes" --strip-components=1
    rm -rf "$destino"
    (
        cd "$fontes"
        AR="zig ar" RANLIB="zig ranlib" CC="zig cc -target $triplo" ./Configure "$configuracao" \
            no-shared no-tests no-apps no-docs no-asm no-module no-engine no-dso no-legacy \
            --libdir=lib --prefix="$destino" > registro.txt 2>&1 \
        && make -j"$(nproc)" build_libs >> registro.txt 2>&1 \
        && make install_dev >> registro.txt 2>&1
    ) || { tail -30 "$fontes/registro.txt" >&2; echo "$alvo: falha ao compilar o OpenSSL" >&2; exit 1; }
    cp "$fontes/LICENSE.txt" "$destino/LICENSE.txt"
    touch "$destino/completo"
    rm -rf "$fontes"
}

rm -rf "$saida"
mkdir -p "$saida" "$CACHE_OPENSSL"
CACHE_OPENSSL="$(cd "$CACHE_OPENSSL" && pwd)"

# Fora da raiz: o configuracao.delprops, de desenvolvimento, pede símbolos de depuração, que
# desligam a otimização.
cp -r "$raiz/fontes" "$trabalho/fontes"
cd "$trabalho"

for alvo in $ALVOS; do
    echo "== $alvo"
    extensao=""
    flags=""
    case "$alvo" in
        windows-*) extensao=".exe" ;;
        *)
            compilar_openssl "$alvo"
            openssl="$CACHE_OPENSSL/$VERSAO_OPENSSL-$alvo"
            # -s: sem os símbolos do OpenSSL, que multiplicam o tamanho do executável.
            flags="-I$openssl/include -L$openssl/lib -s"
            cp "$openssl/LICENSE.txt" "$saida/LICENCA-OPENSSL.txt"
            ;;
    esac

    nome="deldel-$alvo"
    DELEGUA_FLAGS_C="$flags" $ILC fontes/execucao.delegua --alvo "$alvo" --compilador-c "zig cc" -o "$nome"
    [ -f "fontes/$nome$extensao" ] || { echo "$alvo: o executável não foi gerado" >&2; exit 1; }
    mv "fontes/$nome$extensao" "$saida/"

    case "$alvo" in
        windows-*)
            ext_lib=".dll"
            nome_lib="delegua-$alvo.dll"
            ;;
        darwin-*)
            ext_lib=".dylib"
            nome_lib="libdelegua-$alvo.dylib"
            ;;
        *)
            ext_lib=".so"
            nome_lib="libdelegua-$alvo.so"
            ;;
    esac
    DELEGUA_FLAGS_C="$flags" $ILC fontes/delegua.delegua --biblioteca --alvo "$alvo" --compilador-c "zig cc" -o "$nome_lib"
    [ -f "fontes/$nome_lib" ] || { echo "$alvo: a biblioteca dinâmica não foi gerada" >&2; exit 1; }
    mv "fontes/$nome_lib" "$saida/"
done

cd "$saida"
sha256sum deldel-* *delegua-* > SHA256SUMS
ls -l
cat SHA256SUMS
