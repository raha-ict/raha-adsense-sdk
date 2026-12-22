Pod::Spec.new do |s|
  s.name             = 'raha_adsense'
  s.version          = '2.0.0'
  s.summary          = 'Raha AdSense Flutter SDK, iOS part: Apple App Attest.'
  s.homepage         = 'https://raha.af'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Raha' => 'dev@raha.af' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '14.0'
  s.swift_version    = '5.0'
end
