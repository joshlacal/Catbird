import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct CatbirdMacrosPlugin: CompilerPlugin {
  let providingMacros: [Macro.Type] = [
    AppSettingsSchemaMacro.self,
    AppSettingsSyncMacro.self,
    TrackedSettingMacro.self,
    CachedJSONMacro.self,
  ]
}
