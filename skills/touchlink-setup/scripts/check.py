"""Local preflight. Do not read account or connected-device information."""
import platform
import shutil
import subprocess
import sys
from pathlib import Path

def check(root):
    mac = platform.system() == 'Darwin'
    xcode = False
    if mac and shutil.which('xcodebuild'):
        try:
            xcode = subprocess.run(['xcodebuild', '-version'], timeout=12,
                                   capture_output=True, check=False).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            pass
    return {
        'macOS 13+': mac and int(platform.mac_ver()[0].split('.')[0] or '0') >= 13,
        'Python 3.9+': sys.version_info >= (3, 9),
        'Xcode command line': xcode,
        'TouchLink checkout': (root/'mobile/TouchLink.xcodeproj/project.pbxproj').is_file()
            and (root/'native_bridge.py').is_file(),
        'XcodeGen (make only)': bool(shutil.which('xcodegen')),
    }

if __name__ == '__main__':
    for name, present in check(Path(sys.argv[1] if len(sys.argv)>1 else '.')).items():
        print(f'{"OK" if present else "Check"}  {name}')
