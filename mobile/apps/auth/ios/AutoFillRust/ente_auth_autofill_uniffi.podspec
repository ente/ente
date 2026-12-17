Pod::Spec.new do |s|
  s.name = 'ente_auth_autofill_uniffi'
  s.version = '0.1.0'
  s.summary = 'Rust AutoFill codes, matching, and app lock for Ente Auth.'
  s.homepage = 'https://ente.io/auth'
  s.license = { :type => 'AGPL-3.0-only', :file => '../../../../../LICENSE' }
  s.author = 'Ente'
  s.source = { :git => 'https://github.com/ente-io/ente.git', :tag => s.version.to_s }
  s.platforms = { :ios => '15.0', :osx => '15.0' }
  s.swift_version = '6.0'
  s.static_framework = true
  s.source_files = 'Generated/ente_auth_autofill_uniffi.swift', 'Generated/ente_auth_autofill_uniffiFFI.h'

  s.script_phase = {
    :name => 'Build Auth AutoFill Rust library',
    :script => 'sh "$(cd -P "$PODS_TARGET_SRCROOT" && pwd)/../../../../cargokit/build_pod.sh" ../../../../../rust/bindings/uniffi/auth-autofill ente_auth_autofill_uniffi',
    :execution_position => :before_compile,
    :input_files => ['${BUILT_PRODUCTS_DIR}/cargokit_phony'],
    :output_files => ['${PODS_CONFIGURATION_BUILD_DIR}/ente_auth_autofill_uniffi/libente_auth_autofill_uniffi.a'],
  }
  s.user_target_xcconfig = {
    'LIBRARY_SEARCH_PATHS' => '$(inherited) "${PODS_CONFIGURATION_BUILD_DIR}/ente_auth_autofill_uniffi"',
    'OTHER_LDFLAGS' => '$(inherited) -lente_auth_autofill_uniffi',
  }
end
