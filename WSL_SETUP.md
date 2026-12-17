# WSL2 Ubuntu 24.04
Run on Linux storage under your home directory. Open this folder with the VS Code WSL extension. Use a fresh checkout for provisioning. The current checkout already has local tools in ignored .venv and .build directories.

```bash
sudo apt update
sudo apt install git cmake ninja-build gcc g++ make python3-venv python3-dev wget xz-utils file clang libicu-dev libcurl4-openssl-dev libxml2-dev libsqlite3-dev libedit-dev libncurses-dev libz3-dev
python3 -m venv .venv
export PATH="$PWD/.venv/bin:$PWD/.build/swift/usr/bin:$PATH"
python3 -m pip install -U pip
python3 -m pip install west==1.5.0 ninja==1.13.2 setuptools -r python/requirements.txt
mkdir -p .build
cd .build
west init --mr v4.2.0 -o=--depth=1 z
cd z
python3 -m pip install -r zephyr/scripts/requirements-base.txt
west update --narrow -o=--depth=1 hal_nordic cmsis cmsis_6 segger picolibc
cd ..
wget https://github.com/zephyrproject-rtos/sdk-ng/releases/download/v0.17.2/zephyr-sdk-0.17.2_linux-x86_64_minimal.tar.xz
tar xf zephyr-sdk-0.17.2_linux-x86_64_minimal.tar.xz
(cd zephyr-sdk-0.17.2 && ./setup.sh -t arm-zephyr-eabi -h)
wget https://download.swift.org/swift-6.1.2-release/ubuntu2404/swift-6.1.2-RELEASE/swift-6.1.2-RELEASE-ubuntu24.04.tar.gz
tar xf swift-6.1.2-RELEASE-ubuntu24.04.tar.gz
ln -s swift-6.1.2-RELEASE-ubuntu24.04 swift
cd ..
bash tools/check.sh
```
Verify downloaded archives against the vendor releases before installation. This WSL host lacked ensurepip, so pip was bootstrapped inside the local venv. The instructions above install python3-venv instead. Allow about 8 GB. See [Zephyr setup](https://docs.zephyrproject.org/4.2.0/develop/getting_started/index.html) and [Swift releases](https://www.swift.org/install/linux/). Build the board using [FLASHING.md](FLASHING.md).
