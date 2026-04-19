#!/usr/bin/env bash
# 从 simple-icons.org（CC0 开源图标库）自动拉品牌 SVG 放入 Assets.xcassets/Brands/。
# simple-icons 里没有的（中国的银行 / 部分券商 / 美团等）会自动跳过并打印提示，
# 你需要去各家官网手动下载 PNG/SVG，照 docs/brand-logos-guide.md 命名放入。
#
# 用法：bash scripts/fetch-brand-logos.sh
# 可以重复跑——已存在的 imageset 会被覆盖。

set -u
cd "$(dirname "$0")/.." || exit 1

ASSETS="ios/VoiceLedger/Assets.xcassets/Brands"
mkdir -p "$ASSETS"

SUCCESS=()
MISSING=()

download() {
    local slug=$1        # simple-icons 的 slug
    local our_name=$2    # 我们的 imageset 名（brand_xxx）
    local target="$ASSETS/$our_name.imageset"
    local url="https://cdn.simpleicons.org/$slug"

    mkdir -p "$target"
    if curl -fsSL --max-time 15 "$url" -o "$target/$our_name.svg" 2>/dev/null; then
        # simple-icons 返回空时也是 200——校验一下 SVG 是不是完整
        if grep -q "</svg>" "$target/$our_name.svg"; then
            cat > "$target/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "$our_name.svg",
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "preserves-vector-representation" : true
  }
}
JSON
            SUCCESS+=("$our_name ($slug)")
            return 0
        fi
    fi
    # 失败 → 清理空目录
    rm -f "$target/$our_name.svg" "$target/Contents.json"
    rmdir "$target" 2>/dev/null || true
    MISSING+=("$our_name")
    return 1
}

echo "→ 从 simple-icons.org 拉取品牌 SVG..."
echo ""

# 第三方支付
download alipay       brand_alipay
download wechat       brand_wechat
download meituan      brand_meituan
download unionpay     brand_unionpay
download paypal       brand_paypal
download applepay     brand_applepay

# 中国银行（simple-icons 大多没收录，碰运气）
download bankofchina      brand_boc
download icbc             brand_icbc
download chinaconstructionbank brand_ccb
download agriculturalbankofchina brand_abc
download bankofcommunications brand_bocom
download chinamerchantsbank brand_cmb

# 国际银行
download hsbc         brand_hsbc
download chase        brand_chase

# 券商
download robinhood    brand_robinhood
download fidelity     brand_fidelity
download interactivebrokers brand_ibkr
download xueqiu       brand_xueqiu

# 以下基本确定 simple-icons 没有，但尝试一下
download futu         brand_futu
download tiger        brand_tiger
download longbridge   brand_longbridge

echo ""
echo "===================="
echo "✓ 成功 ${#SUCCESS[@]} 个:"
for s in "${SUCCESS[@]}"; do echo "   $s"; done

echo ""
if [[ ${#MISSING[@]} -gt 0 ]]; then
    echo "✗ simple-icons 没有 ${#MISSING[@]} 个（需要自己找）:"
    for m in "${MISSING[@]}"; do echo "   $m"; done
    echo ""
    echo "手动来源参考（按我知道的 VI 公开页）:"
    echo "  brand_cmb   → https://www.cmbchina.com （页脚'关于招商'→ 品牌'）"
    echo "  brand_ccb   → https://www.ccb.com"
    echo "  brand_icbc  → https://www.icbc.com.cn"
    echo "  brand_boc   → https://www.boc.cn"
    echo "  brand_abc   → https://www.abchina.com"
    echo "  brand_bocom → https://www.bankcomm.com"
    echo "  brand_meituan → https://about.meituan.com/brand"
    echo "  brand_unionpay → https://cn.unionpay.com/upowhtml/cn/templates/index"
    echo "  brand_futu  → https://www.futuhk.com/about/press-kit"
    echo "  brand_tiger → https://www.itigerup.com/brand"
    echo "  brand_longbridge → https://longportapp.com"
    echo ""
    echo "或者 Wikipedia Commons 搜相应中英文名："
    echo "  https://commons.wikimedia.org/wiki/Special:Search?search=Alipay+logo"
    echo ""
    echo "下载后放 Assets.xcassets/Brands/<brand_xxx>.imageset/ 里，"
    echo "配对 Contents.json（模板见 docs/brand-logos-guide.md）。"
fi

echo ""
echo "别忘了：cd ios && xcodegen generate 后重启 App。"
