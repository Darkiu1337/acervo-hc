import 'dart:convert';

import 'package:get/get.dart';
import 'package:acervo_hc/src/enum/config_enum.dart';

import '../service/jh_service.dart';
import '../service/log.dart';

MouseSetting mouseSetting = MouseSetting();

class MouseSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  /// Multiplier applied to the platform's scroll delta. Flutter's Linux/Windows
  /// embedders already normalize one wheel notch to 53 logical pixels, so 1.0
  /// is one notch = one standard step; larger values make each notch jump.
  RxDouble wheelScrollSpeed = 1.0.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.mouseSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    wheelScrollSpeed.value = map['wheelScrollSpeed'] ?? wheelScrollSpeed.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'wheelScrollSpeed': wheelScrollSpeed.value,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> saveWheelScrollSpeed(double wheelScrollSpeed) async {
    log.debug('saveWheelScrollSpeed:$wheelScrollSpeed');
    this.wheelScrollSpeed.value = wheelScrollSpeed;
    await saveBeanConfig();
  }
}
