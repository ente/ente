Pod::Spec.new do |s|
  s.name = 'ente_auth_watch_uniffi'
  s.version = '0.1.0'
  s.summary = 'Rust watch protocol and codes for Ente Auth.'
  s.homepage = 'https://ente.io/auth'
  s.license = { :type => 'AGPL-3.0-only', :file => '../../../../../LICENSE' }
  s.author = 'Ente'
  s.source = { :git => 'https://github.com/ente-io/ente.git', :tag => s.version.to_s }
  s.platform = :watchos, '10.0'
  s.swift_version = '6.0'
  s.static_framework = true
  s.source_files = 'Generated/ente_auth_watch.swift', 'Generated/ente_auth_watchFFI.h'

  s.script_phase = {
    :name => 'Build Auth watch Rust library',
    :script => 'sh "$PODS_TARGET_SRCROOT/build-rust.sh"',
    :execution_position => :before_compile,
    :output_files => ['${PODS_CONFIGURATION_BUILD_DIR}/ente_auth_watch_uniffi/libente_auth_watch.a'],
    :always_out_of_date => '1',
  }
  s.user_target_xcconfig = {
    'LIBRARY_SEARCH_PATHS' => '$(inherited) "${PODS_CONFIGURATION_BUILD_DIR}/ente_auth_watch_uniffi"',
    'OTHER_LDFLAGS' => '$(inherited) -lente_auth_watch',
  }
end
