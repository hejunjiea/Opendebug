#ifndef ODIOHIDPrivate_h
#define ODIOHIDPrivate_h

#import <CoreFoundation/CoreFoundation.h>
#import <mach/mach_time.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef double IOHIDFloat;
typedef uint32_t IOOptionBits;

enum {
    kIOHIDDigitizerTransducerTypeHand = 3,
    kIOHIDDigitizerEventRange = 1 << 0,
    kIOHIDDigitizerEventTouch = 1 << 1,
    kIOHIDDigitizerEventPosition = 1 << 2,
};

IOHIDEventRef IOHIDEventCreateDigitizerEvent(
    CFAllocatorRef allocator,
    uint64_t timeStamp,
    uint32_t transducerType,
    uint32_t index,
    uint32_t identity,
    uint32_t eventMask,
    uint32_t buttonMask,
    IOHIDFloat x,
    IOHIDFloat y,
    IOHIDFloat z,
    IOHIDFloat tipPressure,
    IOHIDFloat barrelPressure,
    IOHIDFloat twist,
    Boolean range,
    Boolean touch,
    IOOptionBits options
);

IOHIDEventRef IOHIDEventCreateDigitizerFingerEvent(
    CFAllocatorRef allocator,
    uint64_t timeStamp,
    uint32_t index,
    uint32_t identity,
    uint32_t eventMask,
    IOHIDFloat x,
    IOHIDFloat y,
    IOHIDFloat z,
    IOHIDFloat tipPressure,
    IOHIDFloat twist,
    Boolean range,
    Boolean touch,
    IOOptionBits options
);

void IOHIDEventAppendEvent(IOHIDEventRef parent, IOHIDEventRef child,
                           IOOptionBits options);
void IOHIDEventSetSenderID(IOHIDEventRef event, uint64_t senderID);
void IOHIDEventSetIntegerValue(IOHIDEventRef event, uint32_t field, int32_t value);
void IOHIDEventSetFloatValue(IOHIDEventRef event, uint32_t field,
                             IOHIDFloat value);

IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef key);
CFTypeRef IOHIDServiceClientGetRegistryID(IOHIDServiceClientRef service);
void IOHIDEventSystemClientDispatchEvent(IOHIDEventSystemClientRef client,
                                         IOHIDEventRef event);

#endif /* ODIOHIDPrivate_h */
