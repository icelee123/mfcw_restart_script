#!/bin/sh

# Ash 中没有 BASH_SOURCE，使用 $0 获取当前脚本路径
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ================= 配置项 =================
API_DOMAIN="https://www.heyunidc.cn"
ACCOUNT="your_account"
PASSWORD="you_api_key"
JWT_CACHE_FILE="${SCRIPT_DIR}/jwt_${ACCOUNT}.cache"
# ==========================================

# 检查 jq 是否安装 (OpenWrt 需使用 opkg 安装 jq 和 curl)
if ! command -v jq > /dev/null 2>&1; then
    echo "错误: 请安装 jq curl"
    exit 1
fi

# 从缓存文件读取JWT
get_cached_jwt() {
  if [ -f "$JWT_CACHE_FILE" ]; then
    cat "$JWT_CACHE_FILE"
  fi
}

# ==========================================
# 登录并获取JWT
login_and_cache() {
  local resp
  resp=$(curl -s -X POST "${API_DOMAIN}/v1/login_api" \
    -H "Content-Type: application/json" \
    -d "{\"account\":\"${ACCOUNT}\",\"password\":\"${PASSWORD}\"}")

  local jwt
  jwt=$(echo "$resp" | jq -r '.jwt')

  if [ -z "$jwt" ] || [ "$jwt" = "null" ]; then
    echo "登录失败，无法获取JWT，响应内容：" >&2
    echo "$resp" >&2
    return 1
  fi

  echo "$jwt" > "$JWT_CACHE_FILE"
  echo "$jwt"
}

# 优先使用缓存的JWT，若失效则重新登录
JWT=$(get_cached_jwt)

if [ -n "$JWT" ]; then
  echo "检测到缓存的JWT，验证有效性..."
  HOSTS_RESP=$(curl -s -X GET "${API_DOMAIN}/v1/hosts" \
    -H "authorization: JWT ${JWT}")

  # 如果响应中不存在预期的 data.total，则认为JWT已失效
  if [ -z "$(echo "$HOSTS_RESP" | jq -r '.data.total // empty')" ]; then
    echo "缓存的JWT已失效或过期，正在重新登录..."
    JWT=$(login_and_cache) || exit 1
    HOSTS_RESP=$(curl -s -X GET "${API_DOMAIN}/v1/hosts" \
      -H "authorization: JWT ${JWT}")
  else
    echo "JWT缓存有效！"
  fi
else
  echo "未检测到JWT缓存，首次登录..."
  JWT=$(login_and_cache) || exit 1
  HOSTS_RESP=$(curl -s -X GET "${API_DOMAIN}/v1/hosts" \
    -H "authorization: JWT ${JWT}")
fi

echo "登录成功！"
# 提取所有类型为 dcimcloud 且状态为 Active 的主机 ID
HOST_IDS=$(echo "$HOSTS_RESP" | jq -r '.data.host[] | select(.type == "dcimcloud" and .domainstatus == "Active") | .id')

if [ -z "$HOST_IDS" ]; then
  echo "未找到符合条件的主机。"
  exit 0
fi

# 逐个检查主机状态并自动开机
for HOST_ID in $HOST_IDS; do

  # 从主机列表中提取独占IP地址
  HOST_IP=$(echo "$HOSTS_RESP" | jq -r ".data.host[] | select(.id == ${HOST_ID}) | .dedicatedip")

  echo "----------------------------------------"
  echo "主机 [${HOST_ID}](${HOST_IP:-无独立IP}) 正在检查状态..."

  STATUS_RESP=$(curl -s -X GET "${API_DOMAIN}/v1/hosts/${HOST_ID}/module/status?type=host" \
    -H "authorization: JWT ${JWT}")

  HOST_STATUS=$(echo "$STATUS_RESP" | jq -r '.data.status')
  HOST_DES=$(echo "$STATUS_RESP" | jq -r '.data.des')

  if [ "$HOST_STATUS" = "on" ]; then
    echo "主机 [${HOST_ID}](${HOST_IP:-无独立IP}) 当前状态: ${HOST_DES}，已开机，无需操作。"
  else
    # API显示未开机，先ping确认是否真的不可达
    if [ -n "$HOST_IP" ] && [ "$HOST_IP" != "null" ] && ping -c 3 -W 1 "$HOST_IP" > /dev/null 2>&1; then
      echo "主机 [${HOST_ID}](${HOST_IP}) API显示${HOST_DES}，但ping可达，视为正常运行。"
    else
      echo "主机 [${HOST_ID}](${HOST_IP:-无独立IP}) API显示${HOST_DES}且ping不可达，正在发起硬重启..."

      REBOOT_RESP=$(curl -s -X PUT "${API_DOMAIN}/v1/hosts/${HOST_ID}/module/hard_reboot" \
        -H "authorization: JWT ${JWT}")

      REBOOT_MSG=$(echo "$REBOOT_RESP" | jq -r '.msg')
      echo "硬重启结果: ${REBOOT_MSG}"
    fi
  fi
done

echo "----------------------------------------"
echo "所有主机检查完毕。$(date '+%Y-%m-%d %H:%M:%S')"

