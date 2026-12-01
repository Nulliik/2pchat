"""Runs engine-bot for integration_test/groups_test.dart on a device, over adb.

    python tool/group_bot_bridge.py <engine-bot executable> <port> <device>
    flutter test integration_test/groups_test.dart -d <device> --dart-define=BOT_BRIDGE=127.0.0.1:<port>

WARNING: `flutter test` removes the application and its data from the device.
"""
import json
import socket
import subprocess
import sys
import tempfile
import threading

executable, port, device = sys.argv[1], int(sys.argv[2]), sys.argv[3]


def reverse(number):
    subprocess.run(['adb', '-s', device, 'reverse', f'tcp:{number}', f'tcp:{number}'], check=True)


server = socket.create_server(('127.0.0.1', port))
reverse(port)
connection, _ = server.accept()
bot = subprocess.Popen([executable, tempfile.mkdtemp(prefix='2pchat-bot-')], stdin=subprocess.PIPE, stdout=subprocess.PIPE)


def to_test():
    for line in bot.stdout:
        message = json.loads(line)
        if 'fingerprint' in message:
            reverse(message['port'])
        connection.sendall(line)


threading.Thread(target=to_test, daemon=True).start()
try:
    while data := connection.recv(65536):
        bot.stdin.write(data)
        bot.stdin.flush()
finally:
    bot.stdin.close()
    bot.wait(15)
