#!/bin/sh
# 预置只执行一次：标记在 /etc/config，sysupgrade 保留配置时
# 标记随配置保留，升级后不再覆盖用户改过的设置。
# 每脚本独立标记，避免首开机先跑的脚本写标记后跳过后面的预置。
PRESET_MARK="/etc/config/.frp-gdq-preset-done-98-argon"
[ -f "$PRESET_MARK" ] && exit 0

#=================================================
# Argon 默认主题配置
#=================================================
if [ ! -f /etc/config/argon ]; then
    touch /etc/config/argon
    uci add argon global
fi

uci set argon.@global[0].primary='#4682B4'
uci set argon.@global[0].dark_primary='#4A6B5D'
uci set argon.@global[0].mode='light'
uci set argon.@global[0].transparency='0.3'
uci set argon.@global[0].blur='0.5'
uci set argon.@global[0].blur_dark='0.5'
uci set argon.@global[0].transparency_dark='0.3'
uci set argon.@global[0].online_wallpaper='none'
uci commit argon
touch "$PRESET_MARK"
exit 0
