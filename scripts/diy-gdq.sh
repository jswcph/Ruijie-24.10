#!/bin/bash
# fork 版定制: openssl 符号修正+X30E 4bit+feeds 增补+Go override+AirConnect/UU/Mihomo
# 源自 ~/workspace/ruijie-24.10/upload/scripts/part1.sh [3/7]起, SRC_DIR=fork 根目录
set -eo pipefail
SRC_DIR="${SRC_DIR:-$PWD}"
DEVICE="${DEVICE:-ruijie_rg-x30e}"
GOLANG_OVERRIDE_COMMIT="${GOLANG_OVERRIDE_COMMIT:-57fb205855a52899b79b51cfb02ea7d5d8dc94b7}"
GOLANG_OVERRIDE_REPO="${GOLANG_OVERRIDE_REPO:-https://github.com/coolsnowwolf/packages}"
SMALL_PACKAGE_COMMIT="${SMALL_PACKAGE_COMMIT:-307b556e468aa1cb6580917104eac4e7de5d457e}"
SMALL_PACKAGE_REPO="${SMALL_PACKAGE_REPO:-https://github.com/kenzok8/small-package}"
HOST_GO_VERSION="${HOST_GO_VERSION:-1.27.4}"
cd "${SRC_DIR}"
export TMPDIR="${TMPDIR:-${SRC_DIR}/.tmp}"
export GOCACHE="${GOCACHE:-${SRC_DIR}/.gocache}"
export GOMODCACHE="${GOMODCACHE:-${SRC_DIR}/.gomodcache}"
export GOPATH="${GOPATH:-${SRC_DIR}/.gopath}"
mkdir -p "$TMPDIR" "$GOCACHE" "$GOMODCACHE" "$GOPATH"
df -hT . "$TMPDIR" || true
git log -1 --format='>>> HEAD: %H %ci %s'

#=================================================
# [4/7] X30E SPI 1bit -> 4bit + 设备定义断言
# 厂家为区分 Pro 把 X30E 限在 1bit, 硬件本身支持 4bit
# (用户已在其他项目验证)。Pro 本来就是 4bit, 只断言不改。
# IMAGE_SIZE 原项目 114688k (ubi 114176k + 512k), 原样保留,
# 不改成 GDQ-Bin 的 112640k。
#=================================================
echo "==== [4/7] SPI 4bit 修改与设备断言: ${DEVICE} ===="
X30E_DTSI="${SRC_DIR}/target/linux/mediatek/dts/mt7981b-ruijie-rg-x30e.dtsi"
X30EPRO_DTSI="${SRC_DIR}/target/linux/mediatek/dts/mt7981b-ruijie-rg-x30e-pro.dtsi"
IMAGE_MK="${SRC_DIR}/target/linux/mediatek/image/filogic.mk"
for f in "${X30E_DTSI}" "${X30EPRO_DTSI}" "${IMAGE_MK}"; do
  if [ ! -f "$f" ]; then
    echo "ERROR: 找不到 $f, 原项目树结构变了"
    exit 1
  fi
done
# X30E: 保持上游 1bit (4bit 版刷入不起, 2026-12-23 拆包对比锁定)
# Pro 本来就是 4bit, 只断言不改
if ! grep -q 'spi-tx-bus-width = <1>;' "${X30E_DTSI}" \
   || ! grep -q 'spi-rx-bus-width = <1>;' "${X30E_DTSI}"; then
  echo "ERROR: X30E DTSI 的 SPI bus-width 不是 1/1"
  grep -n 'spi-.*bus-width' "${X30E_DTSI}" || true
  exit 1
fi
echo ">>> X30E SPI 1bit 已确认"
if ! grep -q 'spi-tx-bus-width = <4>;' "${X30EPRO_DTSI}" \
   || ! grep -q 'spi-rx-bus-width = <4>;' "${X30EPRO_DTSI}"; then
  echo "ERROR: X30E Pro DTSI 的 SPI bus-width 不是 4/4"
  grep -n 'spi-.*bus-width' "${X30EPRO_DTSI}" || true
  exit 1
fi
echo ">>> X30E Pro SPI 4bit 已确认"
# 设备定义断言: 两台都在 filogic.mk, IMAGE_SIZE 114688k,
# KERNEL_IN_UBI=1, factory.bin + sysupgrade.bin 双格式
python3 - "${IMAGE_MK}" "${DEVICE}" <<'PY'
import pathlib, re, sys
path, device = pathlib.Path(sys.argv[1]), sys.argv[2]
content = path.read_text()
for dev in ("ruijie_rg-x30e", "ruijie_rg-x30e-pro"):
    blocks = re.findall(r"^define Device/" + re.escape(dev) + r"\n.*?^endef$",
                        content, re.M | re.S)
    if len(blocks) != 1:
        raise SystemExit(f"ERROR: filogic.mk 里 {dev} 定义出现 {len(blocks)} 次")
    block = blocks[0]
    for needle in ("IMAGE_SIZE := 114688k", "KERNEL_IN_UBI := 1",
                   "UBINIZE_OPTS := -E 5", "BLOCKSIZE := 128k",
                   "PAGESIZE := 2048",
                   "IMAGE/factory.bin := append-ubi | check-size $$$$(IMAGE_SIZE)",
                   "IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata"):
        if needle not in block:
            raise SystemExit(f"ERROR: {dev} 定义缺 {needle}, 原项目定义漂移")
    if len(re.findall(r"^TARGET_DEVICES \+= " + re.escape(dev) + r"$",
                      content, re.M)) != 1:
        raise SystemExit(f"ERROR: {dev} 的 TARGET_DEVICES 行数不对")
print(f">>> {device} 设备定义断言通过 (IMAGE_SIZE 114688k, factory+sysupgrade)")
PY
# ubi 分区断言: 0x880000 + 0x6F80000 (与 Ai-Uboot bin-111m 一致)
for dts in mt7981b-ruijie-rg-x30e.dts mt7981b-ruijie-rg-x30e-pro.dts; do
  if ! grep -q 'reg = <0x880000 0x6F80000>;' \
       "${SRC_DIR}/target/linux/mediatek/dts/${dts}"; then
    echo "ERROR: ${dts} 的 ubi 分区不是 <0x880000 0x6F80000>"
    exit 1
  fi
done
echo ">>> ubi 分区 <0x880000 0x6F80000> 已确认"

# openssl1.1 符号修正 (上游 bug, 2026-12-22 编译 #1 双机型失败):
# package/mtk/libs/openssl1.1/Makefile L284/L287/L290 从 OpenSSL 3
# 的 Makefile 抄来 libopenssl-devcrypto/afalg/padlock 三个符号忘了
# 加 1.1 后缀。lite 配置选了 3.x 的 libopenssl-devcrypto, 于是 1.1
# 被打开 enable-devcryptoeng, 但它没有对 kmod-cryptodev 的构建
# 依赖边, cryptodev.h 还没进 staging 就编译 -> 干净构建必挂
# (上游 CI 靠 toolchain 缓存 + 串行重试掩盖)。改回 1.1 自己的
# 符号: libopenssl1.1-devcrypto 未选, 1.1 不开该引擎; OpenSSL 3
# 的 devcrypto 引擎与 kmod-cryptodev 原样保留, 零功能损失。
SSL11_MK="${SRC_DIR}/package/mtk/libs/openssl1.1/Makefile"
if [ ! -f "${SSL11_MK}" ]; then
  echo "ERROR: 找不到 ${SSL11_MK}, 原项目树结构变了"
  exit 1
fi
sed -i \
  -e 's/CONFIG_PACKAGE_libopenssl-devcrypto/CONFIG_PACKAGE_libopenssl1.1-devcrypto/' \
  -e 's/CONFIG_PACKAGE_libopenssl-afalg/CONFIG_PACKAGE_libopenssl1.1-afalg/' \
  -e 's/CONFIG_PACKAGE_libopenssl-padlock/CONFIG_PACKAGE_libopenssl1.1-padlock/' \
  "${SSL11_MK}"
for sym in libopenssl1.1-devcrypto libopenssl1.1-afalg libopenssl1.1-padlock; do
  if ! grep -q "CONFIG_PACKAGE_${sym}" "${SSL11_MK}"; then
    echo "ERROR: openssl1.1 符号修正失败, 缺 CONFIG_PACKAGE_${sym}"
    exit 1
  fi
done
if grep -qE 'CONFIG_PACKAGE_libopenssl-(devcrypto|afalg|padlock)' "${SSL11_MK}"; then
  echo "ERROR: openssl1.1 Makefile 仍有未加 1.1 后缀的错符号"
  grep -nE 'CONFIG_PACKAGE_libopenssl-(devcrypto|afalg|padlock)' "${SSL11_MK}"
  exit 1
fi
echo ">>> openssl1.1 devcrypto/afalg/padlock 符号已修正为 1.1 版"

#=================================================
# [5/7] Feeds 增补 (只加三个自定义 feed, 原 feeds 不动)
# 原项目 feeds.conf.default:
#   packages/luci = RuijieNetworksCommunity fork (openwrt-24.10)
#   routing/telephony = openwrt 官方 (openwrt-24.10)
# 不切 luci 分支 (不像 GDQ-Bin 切 coolsnowwolf luci 24.10),
# Argon 2.4.3 在原 luci feed 里就有 (已核对)。
#=================================================
echo "==== [5/7] 增补自定义 Feeds ===="
FEEDS_FILE="${SRC_DIR}/feeds.conf"
if [ ! -f "${FEEDS_FILE}" ]; then
  FEEDS_FILE="${SRC_DIR}/feeds.conf.default"
fi
if [ ! -f "${FEEDS_FILE}" ]; then
  echo "ERROR: 找不到 feeds.conf 或 feeds.conf.default"
  exit 1
fi
python3 - "${FEEDS_FILE}" <<'PY'
import pathlib, re, sys
path = pathlib.Path(sys.argv[1])
lines = path.read_text().splitlines()
managed = {
    "passwall": "https://github.com/Openwrt-Passwall/openwrt-passwall",
    "passwall_packages": "https://github.com/Openwrt-Passwall/openwrt-passwall-packages",
    "openclash": "https://github.com/vernesong/OpenClash",
}
feed_line = re.compile(r"^\s*src-[\w-]+((?:\s+--\w+(?:=\S+)?)*)\s+(\w+)(?:\s+(\S.*))?$")
seen, output = set(), []
for line in lines:
    active = line.split("#", 1)[0].strip()
    match = feed_line.match(active) if active else None
    if match:
        name = match.group(2)
        if name in managed:
            continue
        if name in seen:
            print(f">>> 删除重复 Feed 定义: {name}")
            continue
        seen.add(name)
    output.append(line)
for name, url in managed.items():
    output.append(f"src-git {name} {url}")
path.write_text("\n".join(output).rstrip() + "\n")
for name in list(managed) + ["packages", "luci", "routing", "telephony"]:
    if name not in seen and name not in managed:
        raise SystemExit(f"ERROR: 原项目 feeds 缺少 {name}, 结构漂移")
print(">>> 自定义 Feed 已增补, 原 feeds 保留")
PY
grep -nE '^[[:space:]]*src-' "${FEEDS_FILE}" || true
unset FEEDS_FILE

#=================================================
# [6/7] 更新 Feeds + Go 覆盖 + 本地包注入 + 安装 + 去重
#=================================================
echo "==== [6/7] 更新并安装所有 Feeds ===="
cd "${SRC_DIR}"
./scripts/feeds update -a
echo ">>> 本次构建实际拉取的插件 Feed 版本 (不钉版, 这里留痕):"
for feed_name in passwall passwall_packages openclash; do
  if [ -d "${SRC_DIR}/feeds/${feed_name}/.git" ]; then
    echo ">>> ${feed_name}: $(git -C "${SRC_DIR}/feeds/${feed_name}" log -1 --format='%H %ci')"
  fi
done

# ---------- Go 工具链覆盖 (同 GDQ-Bin) ----------
echo "==== 覆盖树内 Go 工具链到 1.27+ ===="
GOLANG_TMP="$(mktemp -d)"
git init -q "${GOLANG_TMP}/pkg"
cd "${GOLANG_TMP}/pkg"
git remote add origin "${GOLANG_OVERRIDE_REPO}"
git sparse-checkout init --cone
git sparse-checkout set lang/golang
git fetch -q --depth 1 --filter=blob:none origin "${GOLANG_OVERRIDE_COMMIT}"
git checkout -q FETCH_HEAD
if [ ! -f "${GOLANG_TMP}/pkg/lang/golang/golang/Makefile" ]; then
  echo "ERROR: 覆盖源里找不到 lang/golang/golang/Makefile"
  exit 1
fi
rm -rf "${SRC_DIR}/feeds/packages/lang/golang"
cp -a "${GOLANG_TMP}/pkg/lang/golang" "${SRC_DIR}/feeds/packages/lang/golang"
cd "${SRC_DIR}"
rm -rf "${GOLANG_TMP}"
GO_MK="${SRC_DIR}/feeds/packages/lang/golang/golang/Makefile"
GO_MM="$(grep -E '^GO_VERSION_MAJOR_MINOR:=' "${GO_MK}" | cut -d= -f2)"
echo ">>> 覆盖后 golang 版本: $(grep -E '^GO_VERSION_(MAJOR_MINOR|PATCH):=' "${GO_MK}" | tr '\n' ' ')"
if [ "${GO_MM}" != "1.27" ]; then
  echo "ERROR: 覆盖后的 Go 大版本是 ${GO_MM}, 不是要求的 1.27"
  exit 1
fi

# ---------- AirConnect + UUGameAcc 注入 ----------
# 两者在原项目 feeds 里都没有, 从 small-package 钉住提交
# 只复制目录进 package/ 作本地包, 不整包引入 feed。
echo "==== 注入 AirConnect / UUGameAcc 本地包 ===="
AC_TMP="$(mktemp -d)"
git init -q "${AC_TMP}/sp"
cd "${AC_TMP}/sp"
git remote add origin "${SMALL_PACKAGE_REPO}"
git sparse-checkout init --cone
git sparse-checkout set airconnect luci-app-airconnect luci-app-UUGameAcc
git fetch -q --depth 1 --filter=blob:none origin "${SMALL_PACKAGE_COMMIT}"
git checkout -q FETCH_HEAD
for ac_pkg in airconnect luci-app-airconnect luci-app-UUGameAcc; do
  if [ ! -f "${AC_TMP}/sp/${ac_pkg}/Makefile" ]; then
    echo "ERROR: small-package 源里找不到 ${ac_pkg}"
    exit 1
  fi
  rm -rf "${SRC_DIR}/package/${ac_pkg}"
  cp -a "${AC_TMP}/sp/${ac_pkg}" "${SRC_DIR}/package/${ac_pkg}"
done
cd "${SRC_DIR}"
rm -rf "${AC_TMP}"
echo ">>> AirConnect / UUGameAcc 已注入 package/"

# ---------- 安装 Feeds ----------
./scripts/feeds install -a

# ---------- PassWall / OpenClash 去重 (同 GDQ-Bin) ----------
# luci feed 自带旧版会先占位, 撤掉强制从官方 feed 重装。
for pair in "passwall luci-app-passwall" "openclash luci-app-openclash"; do
  set -- $pair
  feed_name="$1"; pkg_name="$2"
  echo "==== ${pkg_name} 去重 (保留 ${feed_name} feed 源) ===="
  if [ -e "${SRC_DIR}/package/feeds/luci/${pkg_name}" ]; then
    rm -rf "${SRC_DIR}/package/feeds/luci/${pkg_name}"
    ./scripts/feeds install -f -p "${feed_name}" "${pkg_name}"
  fi
  if [ ! -e "${SRC_DIR}/package/feeds/${feed_name}/${pkg_name}" ]; then
    echo "ERROR: ${pkg_name} 没有从 ${feed_name} feed 安装成功"
    exit 1
  fi
  grep -E '^PKG_VERSION' "${SRC_DIR}/package/feeds/${feed_name}/${pkg_name}/Makefile" | head -1
done

# ---------- 同名包碰撞兜底扫描 (同 GDQ-Bin) ----------
echo "==== 同名包碰撞扫描 (自定义 feed 优先) ===="
for cf_feed in passwall passwall_packages openclash; do
  [ -d "${SRC_DIR}/feeds/${cf_feed}" ] || continue
  for cf_dir in "${SRC_DIR}/feeds/${cf_feed}"/*/; do
    [ -f "${cf_dir}Makefile" ] || continue
    cf_pkg="$(basename "${cf_dir}")"
    [ -e "${SRC_DIR}/package/feeds/${cf_feed}/${cf_pkg}" ] && continue
    for cf_other in packages luci routing telephony; do
      if [ -e "${SRC_DIR}/package/feeds/${cf_other}/${cf_pkg}" ]; then
        echo ">>> 碰撞: ${cf_pkg} 已被 ${cf_other} feed 占位, 强制改从 ${cf_feed} feed 安装"
        rm -rf "${SRC_DIR}/package/feeds/${cf_other}/${cf_pkg}"
        ./scripts/feeds install -f -p "${cf_feed}" "${cf_pkg}"
        if [ ! -e "${SRC_DIR}/package/feeds/${cf_feed}/${cf_pkg}" ]; then
          echo "ERROR: ${cf_pkg} 从 ${cf_feed} feed 强制安装失败"
          exit 1
        fi
      fi
    done
  done
done
echo ">>> 同名包碰撞扫描完成"

#=================================================
# [7/7] 编译 Mihomo Meta ARM64 + 关键包校验
#=================================================
echo "==== [7/7] 准备 Mihomo Meta 核心 ===="
cd "${SRC_DIR}"
rm -rf mihomo
git clone --depth=1 --single-branch --branch Meta \
  https://github.com/MetaCubeX/mihomo.git mihomo
cd "${SRC_DIR}/mihomo"
echo ">>> Mihomo Commit: $(git rev-parse --short HEAD)"
go mod download
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 \
  go build -tags with_gvisor -trimpath -ldflags "-s -w" \
  -o "${SRC_DIR}/clash_meta"
if [ ! -f "${SRC_DIR}/clash_meta" ]; then
  echo "ERROR: Mihomo 编译失败, 找不到 clash_meta"
  exit 1
fi
if ! file "${SRC_DIR}/clash_meta" | grep -E "ARM aarch64|ARM64" >/dev/null 2>&1; then
  echo "ERROR: clash_meta 不是 ARM64/aarch64 可执行文件"
  file "${SRC_DIR}/clash_meta"
  exit 1
fi
mkdir -p "${SRC_DIR}/files/etc/openclash/core"
cp "${SRC_DIR}/clash_meta" "${SRC_DIR}/files/etc/openclash/core/clash_meta"
chmod 0755 "${SRC_DIR}/files/etc/openclash/core/clash_meta"
echo ">>> Mihomo ARM64 核心编译并安装成功"
cd "${SRC_DIR}"
rm -rf mihomo clash_meta
go clean -cache -modcache 2>/dev/null || true
df -hT . || true

echo "==== 校验关键包来源 ===="
ARGON_MK="${SRC_DIR}/package/feeds/luci/luci-theme-argon/Makefile"
if [ ! -f "${ARGON_MK}" ]; then
  echo "错误: luci feed 里找不到 luci-theme-argon"
  exit 1
fi
grep -E '^PKG_VERSION|^PKG_RELEASE' "${ARGON_MK}"
if ! grep -q '^PKG_VERSION:=2.4.3' "${ARGON_MK}"; then
  echo "错误: luci feed 的 Argon 版本不是 2.4.3"
  exit 1
fi
echo ">>> Argon 2.4.3 已就位 (原项目 luci feed)"
if [ ! -e "${SRC_DIR}/package/feeds/passwall/luci-app-passwall" ]; then
  echo "错误: luci-app-passwall 不在 package/feeds/passwall 下"
  exit 1
fi
if [ ! -e "${SRC_DIR}/package/feeds/passwall_packages/sing-box" ]; then
  echo "错误: sing-box 不是从 passwall_packages feed 安装的"
  exit 1
fi
grep -E '^PKG_VERSION' "${SRC_DIR}/package/feeds/passwall_packages/sing-box/Makefile" | head -1
echo ">>> PassWall + sing-box 来源已确认"
for ac_pkg in airconnect luci-app-airconnect luci-app-UUGameAcc; do
  if [ ! -f "${SRC_DIR}/package/${ac_pkg}/Makefile" ]; then
    echo "错误: ${ac_pkg} 注入失败"
    exit 1
  fi
done
# 闭源驱动包必须在树内 (package/mtk), 缺了无线必死
if [ ! -d "${SRC_DIR}/package/mtk/drivers" ]; then
  echo "错误: package/mtk/drivers 不存在, 闭源驱动底子漂移"
  exit 1
fi
echo ">>> 闭源驱动 package/mtk 已就位"

echo "==============================================="
echo "       part1.sh 执行完毕"
echo "==============================================="

# Mihomo 核心放入 files overlay (原 part2 逻辑)
chmod +x "${SRC_DIR}/files/etc/init.d/"* 2>/dev/null || true
chmod +x "${SRC_DIR}/files/etc/uci-defaults/"* 2>/dev/null || true

#=================================================
# 版本显示写死进固件（与 CCWrt-GDQ-Bin 同一逻辑）
# DISTRIB_ID / DESCRIPTION = CCWrt-GDQ-bin-<构建日期 YYMMDD>
# RELEASE(%V) / TARGET(%S) / ARCH(%A) / TAINTS(%t) 占位符保留
#=================================================
BUILD_YYMMDD="$(date +%y%m%d)"
case "${BUILD_YYMMDD}" in
  [0-9][0-9][0-9][0-9][0-9][0-9]) ;;
  *) echo "错误: 构建日期异常: ${BUILD_YYMMDD}"; exit 1 ;;
esac
VERSION_NAME="CCWrt-GDQ-bin-${BUILD_YYMMDD}"
RELEASE_TEMPLATE="${SRC_DIR}/package/base-files/files/etc/openwrt_release"
if [ ! -f "${RELEASE_TEMPLATE}" ]; then
  echo "错误: 找不到 ${RELEASE_TEMPLATE}"
  exit 1
fi
for _expected in \
  "DISTRIB_ID='%D'" \
  "DISTRIB_RELEASE='%V'" \
  "DISTRIB_REVISION='%R'" \
  "DISTRIB_TARGET='%S'" \
  "DISTRIB_ARCH='%A'" \
  "DISTRIB_DESCRIPTION='%D %V %C'" \
  "DISTRIB_TAINTS='%t'"
do
  if ! grep -qxF "${_expected}" "${RELEASE_TEMPLATE}"; then
    echo "错误: openwrt_release 模板缺少预期行: ${_expected}"
    exit 1
  fi
done
sed -i \
  -e "s|^DISTRIB_ID=.*|DISTRIB_ID='${VERSION_NAME}'|" \
  -e "s|^DISTRIB_REVISION=.*|DISTRIB_REVISION=''|" \
  -e "s|^DISTRIB_DESCRIPTION=.*|DISTRIB_DESCRIPTION='${VERSION_NAME}'|" \
  "${RELEASE_TEMPLATE}"
for _expected in \
  "DISTRIB_ID='${VERSION_NAME}'" \
  "DISTRIB_RELEASE='%V'" \
  "DISTRIB_REVISION=''" \
  "DISTRIB_TARGET='%S'" \
  "DISTRIB_ARCH='%A'" \
  "DISTRIB_DESCRIPTION='${VERSION_NAME}'" \
  "DISTRIB_TAINTS='%t'"
do
  if ! grep -qxF "${_expected}" "${RELEASE_TEMPLATE}"; then
    echo "错误: 版本写死后模板缺少预期行: ${_expected}"
    exit 1
  fi
done
echo ">>> 系统版本名已写死: ${VERSION_NAME}"
