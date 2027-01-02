import CatbirdShared
import PetrelCatbird

extension APNsEnvironment {
  /// The push service that issued this build's device token.
  ///
  /// It follows the code signature and not the build configuration: a Release build signed
  /// for development holds a development token. The configuration only decides when the
  /// signature's provisioning profile can't be read.
  static var ofThisBuild: APNsEnvironment {
    #if DEBUG
      current(buildDefault: .development)
    #else
      current(buildDefault: .production)
    #endif
  }

  /// The name the push gateway knows this service by.
  var pushGatewayPlatform: BlueCatbirdPushRegisterKey.InputPlatform {
    switch self {
    case .development: .value_apnsSandbox
    case .production: .value_apns
    }
  }
}
