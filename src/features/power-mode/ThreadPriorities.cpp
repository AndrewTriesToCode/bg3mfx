#include "ThreadPriorities.h"
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <mutex>
#include <pthread.h>
#include <vector>

extern "C" pthread_t pthread_main_thread_np(void);

namespace BG3MFXPowerMode {
namespace {
constexpr int LowPriority = 4;
constexpr uint64_t ScanNanoseconds = 3'000'000'000;

struct Worker { pthread_t thread; bool high, low; };
std::mutex lock;  // guards what follows
std::vector<Worker> workers;
Mode mode = Improved;
dispatch_source_t scan;  // runs in Eco only

// Lowering leaves the priority BG3 asked for in the thread's scheduling
// parameters, so setting those again restores it exactly.
void setLow(pthread_t thread, bool low) {
    if (low) {
        thread_precedence_policy_data_t policy{LowPriority - 31};  // relative to the default
        thread_policy_set(pthread_mach_thread_np(thread), THREAD_PRECEDENCE_POLICY, (thread_policy_t)&policy,
                          THREAD_PRECEDENCE_POLICY_COUNT);
        return;
    }
    int policy;
    sched_param parameters;
    if (!pthread_getschedparam(thread, &policy, &parameters)) pthread_setschedparam(thread, policy, &parameters);
}
void updateWorkers() {
    for (Worker &worker : workers) {
        bool low = mode == Eco || (mode == LowPower && worker.high);
        if (low != worker.low) setLow(worker.thread, worker.low = low);
    }
}

// Whether to change this thread: one of BG3's others, by name. Not the workers,
// which report themselves. Texture streaming and file I/O keep their priority, so
// that textures do not arrive late. So do audio, network and system threads, some
// of which have no name.
bool ecoThread(thread_act_t thread, bool low) {
    static const mach_port_t mainThread = pthread_mach_thread_np(pthread_main_thread_np());
    thread_extended_info_data_t info;
    mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
    if (thread_info(thread, THREAD_EXTENDED_INFO, (thread_info_t)&info, &count)) return false;
    // Done already. So a scan rarely gets as far as the pthread functions, which
    // read the thread's own memory: it could be ending.
    if (low && info.pth_priority <= LowPriority) return false;
    if (thread == mainThread) return true;
    for (const char *name : {"GameThread", "ServerWorker thread", "WorkerThreadScheduler"})
        if (!strncmp(info.pth_name, name, sizeof info.pth_name)) return true;
    return false;
}
void updateOthers(bool low) {
    thread_act_array_t threads;
    mach_msg_type_number_t count;
    if (task_threads(mach_task_self(), &threads, &count)) return;
    for (mach_msg_type_number_t i = 0; i < count; ++i) {
        pthread_t thread = ecoThread(threads[i], low) ? pthread_from_mach_thread_np(threads[i]) : nullptr;
        // Lowering a thread that has a QoS class would remove the class for good.
        qos_class_t qos;
        int relative;
        if (thread && !pthread_get_qos_class_np(thread, &qos, &relative) && qos == QOS_CLASS_UNSPECIFIED) setLow(thread, low);
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof *threads);
}
}  // namespace

void setThreadMode(Mode next) {
    std::lock_guard<std::mutex> hold(lock);
    if (next == mode) return;
    const bool leavingEco = mode == Eco;
    mode = next;
    updateWorkers();
    if (next == Eco) {
        updateOthers(true);
        // Threads that start later, or that BG3 gives a new priority.
        scan = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(scan, dispatch_time(DISPATCH_TIME_NOW, ScanNanoseconds), ScanNanoseconds, ScanNanoseconds / 3);
        dispatch_source_set_event_handler(scan, ^{
            std::lock_guard<std::mutex> holdScan(lock);
            if (mode == Eco) updateOthers(true);
        });
        dispatch_resume(scan);
    } else if (leavingEco) {
        dispatch_source_cancel(scan);
        dispatch_release(scan);
        scan = nullptr;
        updateOthers(false);
    }
}

void workerStarted(bool high) {
    std::lock_guard<std::mutex> hold(lock);
    workers.push_back({pthread_self(), high, false});
    updateWorkers();
}
void workerStopped() {
    std::lock_guard<std::mutex> hold(lock);
    workers.erase(std::remove_if(workers.begin(), workers.end(),
                                 [](const Worker &worker) { return worker.thread == pthread_self(); }), workers.end());
}

}  // namespace BG3MFXPowerMode
