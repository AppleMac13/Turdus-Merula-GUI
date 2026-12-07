import CoreFoundation
import Foundation
import IOKit

final class USBDeviceMonitor {
    private let handler: () -> Void
    private var notificationPort: IONotificationPortRef?
    private var runLoopSource: CFRunLoopSource?
    private var iterators: [io_iterator_t] = []

    init(handler: @escaping () -> Void) {
        self.handler = handler
        start()
    }

    deinit {
        if let runLoopSource = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
        }
        for iterator in iterators {
            IOObjectRelease(iterator)
        }
        if let notificationPort = notificationPort {
            IONotificationPortDestroy(notificationPort)
        }
    }

    private func start() {
        guard let port = IONotificationPortCreate(kIOMasterPortDefault) else { return }
        notificationPort = port

        if let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            USBDeviceMonitor.drain(iterator)

            guard let context = context else { return }
            let monitor = Unmanaged<USBDeviceMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.handler()
        }

        for className in ["IOUSBDevice", "IOUSBHostDevice"] {
            for notificationName in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var iterator = io_iterator_t()
                let status = IOServiceAddMatchingNotification(
                    port,
                    notificationName,
                    IOServiceMatching(className),
                    callback,
                    context,
                    &iterator
                )

                guard status == KERN_SUCCESS else { continue }
                iterators.append(iterator)
                USBDeviceMonitor.drain(iterator)
            }
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        var service = IOIteratorNext(iterator)
        while service != 0 {
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
    }
}
