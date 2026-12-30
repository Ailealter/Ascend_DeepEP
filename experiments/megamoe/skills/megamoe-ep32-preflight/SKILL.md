---
name: megamoe-ep32-preflight
description: 先只读核对 Ascend950 双机 EP32 环境，等待用户确认节点和机时后再运行 sequence 边界短测。
metadata:
  short-description: EP32 环境预检和边界短测门禁
---

# MegaMoE EP32 环境预检

## 默认行为

服务于 fork 分支 `megamoe_ep32_1230`。默认只扫描并汇报，禁止自动编译、清卡、reset、杀进程、启动 NPU、修改系统或写入凭据。历史文档中的节点、时间和密码不自动延续。

预检结束后必须停住，等待用户明确给出节点列表、可用机时和允许启动的确认。只有“环境检查通过，允许在 `<节点>` 的 `<时间>` 运行边界短测”这类消息才是启动授权。

## 当前代码与测试入口

- 临时双机脚本 `experiments/megamoe/scripts/run_ep32_boundary.sh`
- 临时环境开关 `DEEPEP_EP32_SEQUENCE_TEST_SEED=1`
- 脚本设置 `warmup=0`、`iters=4`，测试 BS96 和 BS128
- 宏、seed helper、JIT flag 传递代码和脚本均属临时内容，成功后必须删除

## 预检命令

在每台机器执行，敏感信息只记录路径和摘要。

```bash
hostname
id -un
date -Is
git status --short
git branch --show-current
git rev-parse HEAD
git remote -v
git submodule status --recursive

echo "ASCEND_HOME_PATH=$ASCEND_HOME_PATH"
grep '^Version' "$ASCEND_HOME_PATH/compiler/version.info"
command -v bisheng
command -v cmake

python --version
python -c "import torch, torch_npu; print(torch.__version__, torch_npu.__version__)"
python -c "import deep_ep; print(deep_ep.__file__)"
python -m pip show ascend-deepep

git -C third-party/shmem rev-parse HEAD 2>/dev/null || true
echo "SHMEM_ROOT=${SHMEM_ROOT:-<unset>}"
if [[ -n "${SHMEM_ROOT:-}" && -d "$SHMEM_ROOT" ]]; then git -C "$SHMEM_ROOT" rev-parse HEAD 2>/dev/null || true; fi
test -d "$CATLASS_ROOT" && echo "CATLASS_ROOT=$CATLASS_ROOT"
grep -n 'cann_version\|target\|revision' dependencies.lock.json | head -20

hostname -I
npu-smi info
ps -ef | grep -E 'torchrun|python|deep_ep|megamoe' | grep -v grep || true
```

## 版本和拓扑要求

- 目标硬件是 Ascend950。
- CANN 不低于 9.2.0。首次验证推荐两台都用精确的 9.2.0。9.2.1 虽可能通过版本检查，当前分支没有设备回归，不能和 9.2.0 混用。
- 两台机器的 CANN、bisheng、Python、Torch、torch_npu、SHMEM、wheel 和源码 HEAD 必须一致。
- 按 `dependencies.lock.json` 核对 SHMEM revision。预检不重建依赖，不自行切换版本。
- `NODE_RANK` 是机器编号，不是卡 rank。第一台为 `NODE_RANK=0`，global rank 0–15。第二台为 `NODE_RANK=1`，global rank 16–31。
- `MASTER_ADDR` 是第一台机器的数据网地址。确认两台机器互通，`MASTER_PORT` 和 SHMEM 端口可用，`RUN_DIR` 是相同共享绝对路径或明确记录本地输出收集方式。

## 预检报告

报告至少包含预检时间、节点与 `NODE_RANK`、分支和 HEAD、工作树状态、CANN/bisheng、Torch/torch_npu/Python、SHMEM revision、CATLASS、NPU 数量和占用、网络端点、共享目录、阻塞项和警告项。末尾写明“等待用户确认，未启动 NPU”。

以下任一情况都标记为阻塞并停止：版本不一致、CANN 低于 9.2.0、目标不是 Ascend950、SHMEM 不匹配、存在未知 NPU 任务、网络端口不清楚。

## 用户确认后的运行

用户确认后，两台机器在相同 checkout 中设置。第一台机器使用 `NODE_RANK=0`，global rank 为 0–15。第二台机器使用 `NODE_RANK=1`，global rank 为 16–31。

如果 wheel 尚未准备，先在用户确认后的机时内用已核对的 CANN 和 SHMEM 构建一次，记录 wheel 的 SHA-256，并在两台机器安装同一个 wheel。预检阶段不编译，不把未核对的旧 wheel 直接用于短测。

```bash
export NODE_RANK=0  # 第一台。第二台改为 1
export MASTER_ADDR=<第一台机器数据网IP>
export MASTER_PORT=29654
export RUN_DIR=<两台机器都可访问的共享绝对路径>
export CANN_ENV=/path/to/cann/set_env.sh
export CONDA_BASE=/path/to/miniconda
export CONDA_ENV=<已核对的环境名>

bash experiments/megamoe/scripts/run_ep32_boundary.sh
```

如果 SHMEM 数据网和 `MASTER_ADDR` 不同，额外设置 `DEEPEP_SHMEM_ENDPOINT=tcp://<第一台机器SHMEM数据网IP>:26733`。脚本内部会设置临时 seed 开关。不要在预检阶段调用脚本。

## 结果和清理

通过条件是 BS96、BS128 各完成 4 次 launch，没有 trap、timeout 或 sequence mismatch，进程正常退出，`resources.json` 记录实际 EP32 variant。检查：

```bash
find "$RUN_DIR" -name resources.json -print -exec cat {} \;
grep -RniE 'trap|timeout|mismatch|Traceback|error' "$RUN_DIR" || true
```

该短测只验证 sequence 边界算术和跨轮持久化，不能替代长期资源泄漏、CQ 堵塞、精度和性能验证。成功后把输出保留在仓库外，删除临时宏、`Legacy32BoundarySequenceSeed`、JIT flag 传递代码和 `run_ep32_boundary.sh`，再用 `git grep` 和 `git diff --check` 确认无残留。清理提交是否 push 仍需用户明确指令。
