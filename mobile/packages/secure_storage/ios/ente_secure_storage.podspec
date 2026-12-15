Pod::Spec.new do |s|
  s.name = 'ente_secure_storage'
  s.version = '0.0.1'
  s.summary = 'Checked iOS Keychain reads for Flutter secure storage'
  s.homepage = 'https://ente.com'
  s.license = 'AGPL-3.0'
  s.author = { 'Ente' => 'support@ente.com' }
  s.source = { :path => '.' }
  s.source_files = 'Classes/**/*.swift'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'
  s.swift_version = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
