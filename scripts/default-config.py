"""生成 One-KVM 的默认配置数据库 one-kvm.db（写到参数指定的路径）"""
import json
import sqlite3
import sys

# H3 的 USB 控制器只有 4 个端点：键盘 + 两种鼠标 + 虚拟 U 盘刚好用完，
# 所以必须关掉“多媒体键”（consumer），否则虚拟 U 盘无法启用。
#
# ATX 引脚。gpiochip0 是 H3 主 GPIO 控制器，编号 = 组序号 * 32 + 组内序号
# 按键高电平触发，指示灯低电平触发
def gpio(pin, active_level):
    return {"enabled": True, "device": "/dev/gpiochip0",
            "pin": pin, "active_level": active_level}


config = {
    "hid": {"otg_profile": "custom", "otg_functions": {
        "keyboard": True, "mouse_relative": True,
        "mouse_absolute": True, "consumer": False}},
    "atx": {
        "enabled": True,
        "driver": "gpio",
        "hdd": gpio(2, "low"),       # PA2  硬盘灯
        "led": gpio(3, "low"),       # PA3  电源灯
        "reset": gpio(200, "high"),  # PG8  复位键
        "power": gpio(201, "high"),  # PG9  电源键
    },
}

db = sqlite3.connect(sys.argv[1])
db.execute("""CREATE TABLE IF NOT EXISTS config (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL,
    updated_at TEXT NOT NULL DEFAULT (datetime('now')))""")
db.execute("INSERT INTO config (key, value) VALUES ('app_config', ?)",
           (json.dumps(config),))
db.commit()
db.close()
