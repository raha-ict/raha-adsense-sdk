import CryptoKit
import DeviceCheck
import Flutter
import Foundation

/// Apple App Attest for the Raha ad token: proves this is the genuine app on a
/// genuine device. The challenge from the server is hashed here, so the server
/// can rebuild the same client data hash from the challenge it issued.
public class RahaAdsensePlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "raha_adsense/app_attest",
            binaryMessenger: registrar.messenger()
        )
        registrar.addMethodCallDelegate(RahaAdsensePlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let service = DCAppAttestService.shared
        guard service.isSupported else {
            result(FlutterError(code: "unsupported", message: "App Attest is not supported", details: nil))
            return
        }
        let arguments = call.arguments as? [String: Any]
        switch call.method {
        case "generateKey":
            service.generateKey { keyId, error in
                Self.reply(result, keyId, error)
            }
        case "attestKey":
            guard let keyId = arguments?["keyId"] as? String,
                  let challenge = arguments?["challenge"] as? String else {
                return result(Self.badArguments)
            }
            service.attestKey(keyId, clientDataHash: Self.hash(challenge)) { object, error in
                Self.reply(result, object?.base64EncodedString(), error)
            }
        case "generateAssertion":
            guard let keyId = arguments?["keyId"] as? String,
                  let challenge = arguments?["challenge"] as? String else {
                return result(Self.badArguments)
            }
            service.generateAssertion(keyId, clientDataHash: Self.hash(challenge)) { object, error in
                Self.reply(result, object?.base64EncodedString(), error)
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private static let badArguments = FlutterError(
        code: "bad_arguments", message: "keyId and challenge are required", details: nil)

    private static func hash(_ challenge: String) -> Data {
        Data(SHA256.hash(data: Data(challenge.utf8)))
    }

    private static func reply(_ result: FlutterResult, _ value: String?, _ error: Error?) {
        if let value = value {
            result(value)
        } else {
            let code = (error as NSError?).map { String($0.code) } ?? "unknown"
            result(FlutterError(code: "app_attest_failed", message: code, details: nil))
        }
    }
}
