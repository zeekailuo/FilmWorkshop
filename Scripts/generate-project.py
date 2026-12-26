#!/usr/bin/env python3
"""Deterministic Xcode project generator, stdlib only. No package installation."""
from pathlib import Path
import hashlib,json,subprocess
R=Path(__file__).resolve().parents[1]; objects={}
subprocess.run(['python3',str(R/'Scripts/prepare-ios-adapter.py')],check=True)

# Keep the build phase incremental as the resource and shader sets evolve.
engine = R / 'ThirdParty/SpektraLab/engine'
inputs = {R/'Scripts/build-metal.sh', R/'Scripts/prepare-ios-adapter.py',
          engine/'src/gpu/metal_gpu.cpp', R/'FilmWorkshop/Shaders/Grade.metal'}
inputs.update((engine/'src/shaders').glob('*.metal'))
inputs.add(engine/'src/shaders/spk_common.h')
for folder in (R/'FilmWorkshop/Resources', engine/'resources', engine/'resources_product'):
    inputs.update(p for p in folder.rglob('*') if p.is_file() and not p.name.startswith('.') and p.suffix != '.metallib')
filelist = R / 'Scripts/MetalInputs.xcfilelist'
content = ''.join('$(SRCROOT)/' + str(p.relative_to(R)) + '\n' for p in sorted(inputs, key=str))
if not filelist.exists() or filelist.read_text() != content:
    filelist.write_text(content)

# An existing Xcode project is user-owned: add sources in place and preserve
# all app settings, signing, target attributes and Xcode's formatting.
project_file = R/'FilmWorkshop.xcodeproj/project.pbxproj'
if project_file.exists():
 import re
 raw = project_file.read_text()
 parsed = json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',str(project_file)]))
 existing = parsed['objects']
 paths = {v.get('path'):k for k,v in existing.items() if v.get('isa')=='PBXFileReference'}
 def stable(s): return hashlib.sha1(s.encode()).hexdigest()[:24].upper()
 def append_array(object_id, field, entries):
  global raw
  if not entries: return
  pattern = r'('+object_id+r'(?: /\*[^\n]*?\*/)?\s*=\s*\{[^}]*?\b'+field+r'\s*=\s*\()'
  raw, count = re.subn(pattern, lambda m: m[1]+'\n'+''.join('\t\t\t\t'+e+',\n' for e in entries), raw, count=1)
  if count != 1: raise RuntimeError('Cannot safely update '+object_id+':'+field)
 new_objects=[]; new_refs=[]
 for target_id,target in list(existing.items()):
  if target.get('isa') != 'PBXNativeTarget': continue
  name=target['name']; app=name=='FilmWorkshop'; ui=name.endswith('UITests')
  candidates=sorted([*R.glob('FilmWorkshop/**/*.swift'),*R.glob('SharedCore/**/*.swift')]) if app else [p for p in sorted((R/'Tests').rglob('*.swift')) if ('UITests' in p.name)==ui]
  phase=next(x for x in target['buildPhases'] if existing[x]['isa']=='PBXSourcesBuildPhase')
  members={existing[x]['fileRef'] for x in existing[phase]['files']}
  additions=[]
  for file in candidates:
   path=str(file.relative_to(R)); ref=paths.get(path)
   if not ref:
    ref=stable('ref:'+path); paths[path]=ref; new_refs.append(ref+' /* '+path+' */')
    new_objects.append(ref+' /* '+path+' */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = '+json.dumps(path)+'; sourceTree = SOURCE_ROOT;};')
   if ref not in members:
    bf=stable(name+'build:'+path)
    new_objects.append(bf+' /* '+path+' in Sources */ = {isa = PBXBuildFile; fileRef = '+ref+';};')
    additions.append(bf+' /* '+path+' in Sources */')
  append_array(phase,'files',additions)
  if not app:
   app_target=next(v for v in existing.values() if v.get('isa')=='PBXNativeTarget' and v['name']=='FilmWorkshop')
   app_configs=existing[app_target['buildConfigurationList']]['buildConfigurations']
   deployment={existing[x]['name']:existing[x]['buildSettings'].get('IPHONEOS_DEPLOYMENT_TARGET','18.0') for x in app_configs}
   for config in existing[target['buildConfigurationList']]['buildConfigurations']:
    version=deployment[existing[config]['name']]
    pattern=r'('+config+r'(?: /\*[^\n]*?\*/)?\s*=\s*\{.*?\bIPHONEOS_DEPLOYMENT_TARGET\s*=\s*)[^;]+;'
    raw,count=re.subn(pattern,lambda m:m[1]+version+';',raw,count=1,flags=re.S)
    if count != 1: raise RuntimeError('Cannot align test deployment target')
 main=existing[parsed['rootObject']]['mainGroup']
 append_array(main,'children',new_refs)
 if new_objects:
  raw=re.sub(r'(\bobjects\s*=\s*\{)',lambda m:m[1]+'\n'+''.join('\t\t'+x+'\n' for x in new_objects),raw,count=1)
 if raw != project_file.read_text(): project_file.write_text(raw)
 print('Synchronized sources; preserved existing app settings and aligned test deployment targets.')
 raise SystemExit(0)

def uid(s): return hashlib.sha1(s.encode()).hexdigest()[:24].upper()
def q(s): return json.dumps(str(s),ensure_ascii=False)
def obj(key,body):
 i=uid(key); objects[i]=body; return i
def arr(xs): return '('+','.join(xs)+',)' if xs else '()'
def cfglist(key,settings):
 ids=[]
 for mode in ['Debug','Release']:
  v={**settings,'SWIFT_ACTIVE_COMPILATION_CONDITIONS':'DEBUG' if mode=='Debug' else '', 'SWIFT_OPTIMIZATION_LEVEL': '-Onone' if mode=='Debug' else '-O','GCC_OPTIMIZATION_LEVEL':'2','ENABLE_TESTABILITY':'YES' if mode=='Debug' else 'NO'}
  ids.append(obj(key+mode,'{isa=XCBuildConfiguration; name='+mode+'; buildSettings={'+''.join(k+'='+q(x)+';' for k,x in sorted(v.items()))+'};}'))
 return obj(key+'configs','{isa=XCConfigurationList; buildConfigurations='+arr(ids)+'; defaultConfigurationIsVisible=0; defaultConfigurationName=Release;}')
common={'SDKROOT':'iphoneos','IPHONEOS_DEPLOYMENT_TARGET':'18.0','SWIFT_VERSION':'6.0','SWIFT_STRICT_CONCURRENCY':'complete','TARGETED_DEVICE_FAMILY':'1','CODE_SIGN_STYLE':'Automatic','DEVELOPMENT_TEAM':'','CLANG_CXX_LANGUAGE_STANDARD':'c++20','CLANG_ENABLE_MODULES':'YES','CLANG_ENABLE_OBJC_ARC':'NO','ENABLE_USER_SCRIPT_SANDBOXING':'NO','OTHER_CPLUSPLUSFLAGS':'$(inherited) -fblocks','HEADER_SEARCH_PATHS':'$(SRCROOT)/ThirdParty/SpektraLab/engine/include $(SRCROOT)/ThirdParty/SpektraLab/engine/src $(SRCROOT)/ThirdParty/SpektraLab/engine/src/core $(SRCROOT)/ThirdParty/SpektraLab/engine/src/gpu $(SRCROOT)/ThirdParty/SpektraLab/engine/third_party/metal-cpp','SWIFT_OBJC_BRIDGING_HEADER':'FilmWorkshop/App/FilmWorkshop-Bridging-Header.h','OTHER_LDFLAGS':'$(inherited) -lc++ -framework Metal -framework QuartzCore -framework CoreText -framework CoreGraphics -framework Accelerate','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','GENERATE_INFOPLIST_FILE':'YES','MARKETING_VERSION':'0.1.0','CURRENT_PROJECT_VERSION':'1'}
refs=[]; file_refs={}
def fileref(path,kind):
 i=obj('ref:'+path,'{isa=PBXFileReference; lastKnownFileType='+q(kind)+'; path='+q(path)+'; sourceTree=SOURCE_ROOT;}'); refs.append(i);file_refs[path]=i;return i
swift=[str(p.relative_to(R)) for p in sorted((R/'FilmWorkshop').rglob('*.swift'))]+[str(p.relative_to(R)) for p in sorted((R/'SharedCore').rglob('*.swift'))]
cpp=[str(p.relative_to(R)) for d in ['core','gpu','pipeline'] for p in sorted((R/'ThirdParty/SpektraLab/engine/src'/d).glob('*.cpp')) if p.name not in ['vulkan_gpu.cpp','metal_gpu.cpp']]+['build/AdaptedSources/metal_gpu_ios.cpp']
for p in swift+cpp:fileref(p,'sourcecode.swift' if p.endswith('.swift') else 'sourcecode.cpp.cpp')
for p in sorted((R/'Tests').rglob('*.swift')):fileref(str(p.relative_to(R)),'sourcecode.swift')
res=obj('resourcesref','{isa=PBXFileReference; lastKnownFileType=folder; path=WorkshopResources; sourceTree=BUILT_PRODUCTS_DIR;}');refs.append(res)
products=[];targets=[]
appID=uid('target:FilmWorkshop')
for name,typ in [('FilmWorkshop','application'),('FilmWorkshopTests','bundle.unit-test'),('FilmWorkshopUITests','bundle.ui-testing')]:
 isapp=name=='FilmWorkshop'; isui=name.endswith('UITests'); ext='app' if isapp else 'xctest'
 product=obj(name+'product','{isa=PBXFileReference; explicitFileType='+q('wrapper.application' if isapp else 'wrapper.cfbundle')+'; path='+q(name+'.'+ext)+'; sourceTree=BUILT_PRODUCTS_DIR;}');products.append(product)
 sources=swift+cpp if isapp else [p for p in file_refs if p.startswith('Tests/') and (('UITests' in p)==isui)]
 bfs=[obj(name+'build:'+p,'{isa=PBXBuildFile; fileRef='+file_refs[p]+';}') for p in sources]
 phases=[]
 if isapp:phases.append(obj('metalphase','{isa=PBXShellScriptBuildPhase; buildActionMask=2147483647; files=(); inputFileListPaths=("$(SRCROOT)/Scripts/MetalInputs.xcfilelist"); outputPaths=("$(SRCROOT)/build/AdaptedSources/metal_gpu_ios.cpp","$(BUILT_PRODUCTS_DIR)/WorkshopResources/engine/spektrafilm.metallib","$(BUILT_PRODUCTS_DIR)/WorkshopResources/grade.metallib","$(DERIVED_FILE_DIR)/WorkshopResources.stamp"); name="Build iOS Metal and bundle engine"; shellPath=/bin/bash; shellScript="\\\"$SRCROOT/Scripts/build-metal.sh\\\""; runOnlyForDeploymentPostprocessing=0;}'))
 phases.append(obj(name+'sources','{isa=PBXSourcesBuildPhase; buildActionMask=2147483647; files='+arr(bfs)+'; runOnlyForDeploymentPostprocessing=0;}'))
 rbf=[obj('resourcesbuild','{isa=PBXBuildFile; fileRef='+res+';}')] if isapp else []
 phases.append(obj(name+'resources','{isa=PBXResourcesBuildPhase; buildActionMask=2147483647; files='+arr(rbf)+'; runOnlyForDeploymentPostprocessing=0;}'))
 deps=[]
 settings={**common,'PRODUCT_NAME':name,'PRODUCT_BUNDLE_IDENTIFIER':'local.filmworkshop.development'+('' if isapp else '.'+name),'LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks @loader_path/Frameworks'}
 if isapp:settings.update({'INFOPLIST_KEY_CFBundleDisplayName':'胶片工坊','INFOPLIST_KEY_NSCameraUsageDescription':'胶片工坊使用相机拍摄照片，用于本地胶片冲洗。拍摄仅在本机完成，不上传照片。','INFOPLIST_KEY_NSPhotoLibraryUsageDescription':'选择照片进行本地胶片冲洗。','INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription':'将完成的照片保存到系统相册。','INFOPLIST_KEY_UILaunchScreen_Generation':'YES','INFOPLIST_KEY_UIApplicationSceneManifest_Generation':'YES','INFOPLIST_KEY_UISupportedInterfaceOrientations':'UIInterfaceOrientationPortrait','INFOPLIST_KEY_UIUserInterfaceStyle':'Dark'})
 else:
  settings.pop('SWIFT_OBJC_BRIDGING_HEADER');settings['TEST_TARGET_NAME']='FilmWorkshop'
  if not isui:settings.update({'TEST_HOST':'$(BUILT_PRODUCTS_DIR)/FilmWorkshop.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/FilmWorkshop','BUNDLE_LOADER':'$(TEST_HOST)'})
  dep=obj(name+'dependency','{isa=PBXTargetDependency; target='+appID+';}');deps.append(dep)
 cfg=cfglist(name,settings)
 target=obj('target:'+name,'{isa=PBXNativeTarget; name='+name+'; productName='+name+'; productReference='+product+'; productType='+q('com.apple.product-type.'+typ)+'; buildConfigurationList='+cfg+'; buildPhases='+arr(phases)+'; buildRules=(); dependencies='+arr(deps)+';}');targets.append(target)
pg=obj('products','{isa=PBXGroup; name=Products; children='+arr(products)+'; sourceTree="<group>";}')
mg=obj('main','{isa=PBXGroup; children='+arr(refs+[pg])+'; sourceTree="<group>";}')
pc=cfglist('project',{'SDKROOT':'iphoneos','IPHONEOS_DEPLOYMENT_TARGET':'18.0','ALWAYS_SEARCH_USER_PATHS':'NO','ENABLE_USER_SCRIPT_SANDBOXING':'NO'})
proj=obj('project','{isa=PBXProject; attributes={LastUpgradeCheck=2700;}; buildConfigurationList='+pc+'; compatibilityVersion="Xcode 14.0"; developmentRegion=zh_CN; knownRegions=(zh_CN,en,Base); mainGroup='+mg+'; productRefGroup='+pg+'; projectDirPath=""; projectRoot=""; targets='+arr(targets)+';}')
out=R/'FilmWorkshop.xcodeproj';out.mkdir(exist_ok=True)
(out/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion=1; classes={}; objectVersion=56; objects={\n'+''.join(k+'='+v+';\n' for k,v in objects.items())+'}; rootObject='+proj+';}\n')
scheme=out/'xcshareddata/xcschemes';scheme.mkdir(parents=True,exist_ok=True)
def br(name):return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target:"+name)}" BuildableName="{name}.{"app" if name=="FilmWorkshop" else "xctest"}" BlueprintName="{name}" ReferencedContainer="container:FilmWorkshop.xcodeproj"/>'
(scheme/'FilmWorkshop.xcscheme').write_text('<?xml version="1.0" encoding="UTF-8"?><Scheme LastUpgradeVersion="2700" version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">'+br('FilmWorkshop')+'</BuildActionEntry></BuildActionEntries></BuildAction><TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES"><Testables>'+''.join('<TestableReference skipped="NO">'+br(n)+'</TestableReference>' for n in ['FilmWorkshopTests','FilmWorkshopUITests'])+'</Testables></TestAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">'+br('FilmWorkshop')+'</BuildableProductRunnable></LaunchAction><ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">'+br('FilmWorkshop')+'</BuildableProductRunnable></ProfileAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>')
print('Generated FilmWorkshop.xcodeproj')
