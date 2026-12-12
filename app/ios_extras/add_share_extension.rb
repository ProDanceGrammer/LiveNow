# Adds the LiveNow Share Extension to the generated ios/ project (CI, after
# `flutter create`): copies ios_extras/share_extension into ios/ShareExtension,
# adds an app-extension target, embeds it in Runner (before Flutter's "Thin
# Binary" script, which otherwise makes a build cycle) and makes Runner depend
# on it. Run from app/: `ruby ios_extras/add_share_extension.rb`.
require 'fileutils'
require 'xcodeproj'

src_dir = File.join(__dir__, 'share_extension')
dst_dir = 'ios/ShareExtension'
FileUtils.mkdir_p(dst_dir)
FileUtils.cp(File.join(src_dir, 'ShareViewController.swift'), dst_dir)

# The extension's version must match the app's: take it from pubspec.yaml.
version = File.read('pubspec.yaml')[/^version:\s*([^\s]+)/, 1] || '1.0.0+1'
name, build = version.split('+')
plist = File.read(File.join(src_dir, 'Info.plist'))
  .sub('LIVENOW_VERSION', name)
  .sub('LIVENOW_BUILD', build || '1')
File.write(File.join(dst_dir, 'Info.plist'), plist)

project = Xcodeproj::Project.open('ios/Runner.xcodeproj')
abort 'ShareExtension already added' if project.targets.any? { |t| t.name == 'ShareExtension' }
app = project.targets.find { |t| t.name == 'Runner' } or abort 'no Runner target'

ext = project.new_target(:app_extension, 'ShareExtension', :ios, '15.5')
group = project.main_group.new_group('ShareExtension', 'ShareExtension')
ext.add_file_references([group.new_reference('ShareViewController.swift')])
group.new_reference('Info.plist')

# Flutter builds Debug / Release / Profile: give the extension all three.
unless ext.build_configurations.any? { |c| c.name == 'Profile' }
  ext.add_build_configuration('Profile', :release)
end
app_id = app.build_configurations.first.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] || 'io.livenow.livenow'
ext.build_configurations.each do |c|
  s = c.build_settings
  s['INFOPLIST_FILE'] = 'ShareExtension/Info.plist'
  s['GENERATE_INFOPLIST_FILE'] = 'NO'
  s['PRODUCT_BUNDLE_IDENTIFIER'] = "#{app_id}.ShareExtension"
  s['PRODUCT_NAME'] = '$(TARGET_NAME)'
  s['SWIFT_VERSION'] = '5.0'
  s['IPHONEOS_DEPLOYMENT_TARGET'] = '15.5'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['SKIP_INSTALL'] = 'YES'
  # Xcode refuses an extension built with NO; ShareViewController opens
  # LiveNow through the Objective-C runtime instead.
  s['APPLICATION_EXTENSION_API_ONLY'] = 'YES'
  s['LD_RUNPATH_SEARCH_PATHS'] = ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks']
  s['CODE_SIGN_STYLE'] = 'Manual'
  s['CODE_SIGN_IDENTITY'] = ''
  s['CODE_SIGNING_REQUIRED'] = 'NO'
  s['CODE_SIGNING_ALLOWED'] = 'NO'
end

embed = app.new_copy_files_build_phase('Embed Foundation Extensions')
embed.symbol_dst_subfolder_spec = :plug_ins
file = embed.add_file_reference(ext.product_reference, true)
file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
app.build_phases.delete(embed)
thin = app.build_phases.index { |p| p.respond_to?(:name) && p.name.to_s.include?('Thin Binary') }
app.build_phases.insert(thin || app.build_phases.length, embed)
app.add_dependency(ext)

project.save
puts "ShareExtension added (#{app_id}.ShareExtension, version #{version})"
