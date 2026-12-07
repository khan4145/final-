#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="/home/khan/F1Tenth-Repository"
FINAL_DIR="${REPO_DIR}/final_exam"
BAG_DIR="${FINAL_DIR}/bags/catalunya_2cars_$(date +%Y%m%d_%H%M%S)"
LOG_DIR="${FINAL_DIR}/logs"
mkdir -p "${FINAL_DIR}/bags" "${LOG_DIR}"

echo "[1/5] Sourcing ROS 2 Humble and building packages..."
set +u
source /opt/ros/humble/setup.bash
set -u
cd "${REPO_DIR}"
colcon build --packages-select f1tenth_gym_ros controllers
set +u
source "${REPO_DIR}/install/setup.bash"
set -u

PIDS=()
BAG_PID=""
STOPPED=0

stop_nodes() {
    if [[ "${STOPPED}" -eq 1 ]]; then
        return
    fi
    STOPPED=1
    echo ""
    echo "Stopping all nodes cleanly..."
    if [[ -n "${BAG_PID}" ]] && kill -0 "${BAG_PID}" 2>/dev/null; then
        # SIGINT lets ros2 bag record flush metadata.yaml and sqlite3 cleanly
        kill -INT "${BAG_PID}" || true
        wait "${BAG_PID}" 2>/dev/null || true
    fi
    for pid in "${PIDS[@]:-}"; do
        if kill -0 "${pid}" 2>/dev/null; then
            kill -INT "${pid}" || true
        fi
    done
    sleep 2
    for pid in "${PIDS[@]:-}"; do
        if kill -0 "${pid}" 2>/dev/null; then
            kill -TERM "${pid}" || true
        fi
    done
}
trap stop_nodes EXIT INT TERM

echo "[2/5] Launching F1TENTH simulator (Catalunya, 2 cars on track)..."
ros2 launch f1tenth_gym_ros gym_bridge_launch.py >"${LOG_DIR}/sim.log" 2>&1 &
PIDS+=($!)
sleep 4

echo "[3/5] Starting secondary car (opp_racecar, normal speed)..."
ros2 run controllers opp_normal_driver_node >"${LOG_DIR}/opp_driver.log" 2>&1 &
PIDS+=($!)
sleep 1

echo "[4/5] Starting rosbag2 recording -> ${BAG_DIR}"
ros2 bag record -a -o "${BAG_DIR}" >"${LOG_DIR}/bag_record.log" 2>&1 &
BAG_PID=$!
sleep 2

echo "[5/5] Starting main car (ego_racecar, high speed) + lap timer..."
ros2 run controllers ego_fast_gap_node >"${LOG_DIR}/ego_driver.log" 2>&1 &
PIDS+=($!)

: > "${LOG_DIR}/lap_timer.log"
ros2 run controllers lap_timer_node >"${LOG_DIR}/lap_timer.log" 2>&1 &
TIMER_PID=$!
PIDS+=("${TIMER_PID}")

printed_lines=0
while kill -0 "${TIMER_PID}" 2>/dev/null; do
    total_lines=$(wc -l < "${LOG_DIR}/lap_timer.log" || echo 0)
    if [[ "${total_lines}" -gt "${printed_lines}" ]]; then
        sed -n "$((printed_lines + 1)),${total_lines}p" "${LOG_DIR}/lap_timer.log"
        printed_lines="${total_lines}"
    fi
    if grep -q "SUCCESS:" "${LOG_DIR}/lap_timer.log"; then
        echo "Target 10 clean laps achieved!"
        break
    fi
    sleep 1
done

stop_nodes
echo "Verifying recorded bag..."
ros2 bag info "${BAG_DIR}" | tee "${LOG_DIR}/bag_info.txt"
echo "Bag saved at: ${BAG_DIR}"
