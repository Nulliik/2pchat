import 'dart:async';
import 'dart:io';

Future<void> stopRouteProcess(Process child) async {
  try {
    await child.exitCode.timeout(const Duration(seconds: 2));
  } on TimeoutException {
    child.kill();
    await child.exitCode.timeout(const Duration(seconds: 2));
  }
}
