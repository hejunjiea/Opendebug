#!/usr/bin/env python3

import unittest
import subprocess
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
import sys
sys.path.insert(0, str(Path(__file__).resolve().parent / "support"))
from daemon_source import daemon_source


class ODebugUploadMemoryTests(unittest.TestCase):
    def setUp(self):
        self.source = daemon_source(ROOT)

    def test_readonly_helper_pools_release_temporary_objects_on_return(self):
        def extract(name):
            start = self.source.index(name)
            return self.source[start:self.source.index("\n}\n", start) + 2]

        logging = extract("void applog(NSString *fmt, ...)")
        marker = extract("BOOL odbgSafeModeActive(void)")
        provider = r'''#import <Foundation/Foundation.h>
NSUInteger made=0, disposed=0;
@interface Canary : NSObject @end
@implementation Canary
- (instancetype)init { if ((self=[super init])) made++; return self; }
- (void)dealloc { disposed++; [super dealloc]; }
@end
@interface Probe : NSObject @end
@implementation Probe
- (NSString *)description { [[[Canary alloc] init] autorelease]; return @"probe"; }
- (const char *)fileSystemRepresentation { [[[Canary alloc] init] autorelease]; return "/memory-probe"; }
@end
Probe *memoryProbe(void) { return [[[Probe alloc] init] autorelease]; }
'''
        harness = r'''#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdio.h>
#include <stdarg.h>
extern NSUInteger made, disposed;
@interface Probe : NSObject
- (const char *)fileSystemRepresentation;
@end
extern Probe *memoryProbe(void);
static NSString *gLogPath=nil;
static int mode, calls;
static Probe *markerPath(void) { return memoryProbe(); }
static Probe *markerLinkPath(void) { return memoryProbe(); }
static int markerAccess(const char *path,int flag) {
    (void)path;(void)flag;calls++;
    return (mode==1 && calls==1) || (mode==3 && calls==2) ? 0 : -1;
}
static int markerStat(const char *path,struct stat *st) {
    (void)path;
    if(mode==4)return -1;
    st->st_mode=mode==2 ? S_IFREG : S_IFLNK;return 0;
}
LOG_HELPER
#define access markerAccess
#define lstat markerStat
MARKER_HELPER
int main(void) { @autoreleasepool {
    Probe *p=memoryProbe();applog(@"probe=%@",p);
    if (!made || made!=disposed) return 11;
    BOOL expected[]={NO,YES,YES,YES,NO};
    for(mode=0;mode<5;mode++) {
        calls=0;
        if(odbgSafeModeActive()!=expected[mode])return 12;
        if(made!=disposed)return 20+mode;
    }
}return 0;}
'''
        def without_pool(text):
            text = text.replace("    @autoreleasepool {\n", "", 1)
            head, tail = text.rsplit("    }\n}", 1)
            return head + "}" + tail

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path / "provider.m").write_text(provider)
            subprocess.run(["xcrun","clang","-fno-objc-arc","-c",str(path / "provider.m"),"-o",str(path / "provider.o")],check=True)
            variants = [(logging, marker, 0), (without_pool(logging), marker, 11),
                        (logging, without_pool(marker), 20)]
            for i, (log_body, marker_body, expected_exit) in enumerate(variants):
                unit = path / f"fixture-{i}.m"
                unit.write_text(harness.replace("LOG_HELPER",log_body).replace("MARKER_HELPER",marker_body))
                binary = path / f"fixture-{i}"
                subprocess.run(["xcrun","clang","-fobjc-arc","-fblocks","-framework","Foundation",str(unit),str(path / "provider.o"),"-o",str(binary)],check=True)
                result = subprocess.run([str(binary)],capture_output=True,text=True)
                self.assertEqual(result.returncode, expected_exit, result.stderr)

    def test_postinst_reloads_the_named_daemon_without_a_plist_bootout_path(self):
        import os
        source = (ROOT / "layout/DEBIAN/postinst").read_text()
        start = source.index('if [ -f "$SVC" ]; then', source.index('sign_for_launchd "$BIN"'))
        block = source[start:source.index("\nfi",start)+3]
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp); bindir=path/"bin";bindir.mkdir()
            svc=path/"service.plist";svc.write_text("")
            events=path/"events"
            fake=bindir/"launchctl"
            fake.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$EVENT_FILE"\nexit 0\n')
            fake.chmod(0o755)
            env=dict(os.environ,PATH=str(bindir)+":/usr/bin:/bin",SVC=str(svc),EVENT_FILE=str(events))
            block=block.replace("/var/jb/bin/launchctl",str(path/"unavailable-native-launchctl"))
            subprocess.run(["/bin/sh","-c",block],env=env,check=True)
            self.assertEqual(events.read_text().splitlines(),[
                "bootout system/com.tanyou.odebugd", "bootstrap system "+str(svc),
                "print system/com.tanyou.odebugd"])

    def test_client_loop_drains_autorelease_temporaries_per_command(self):
        start = self.source.index("void clientLoop(int fd)")
        end = self.source.index("void *clientThread", start)
        loop = self.source[start:end]
        self.assertIn("@autoreleasepool {", loop)
        self.assertLess(
            loop.index("@autoreleasepool {"),
            loop.index('NSString *line = [pending substringToIndex:nl.location];'),
        )

    def test_putb_command_logging_redacts_payload(self):
        self.assertIn('@"!putb <redacted>"', self.source)
        self.assertIn("odbgCommandLogSummary", self.source)
        self.assertNotIn('applog(@"cmd: %@", cmd);', self.source)
        self.assertNotIn('applog(@"[ok] %@ 完成", cmd);', self.source)
        self.assertIn("odbgCommandLogSummary(cmd)", self.source)

    def test_log_command_reads_the_file_tail_after_rotation_size_growth(self):
        self.assertIn("tailFileFromEnd", self.source)
        self.assertIn("NSFileHandle", self.source)
        self.assertIn("seekToFileOffset", self.source)
        self.assertNotIn("stringFromFile(gLogPath, 512 * 1024)", self.source)

    def test_string_from_file_does_not_load_an_unbounded_file(self):
        start = self.source.index("NSString *stringFromFile")
        end = self.source.index("NSString *tailFileFromEnd", start)
        helper = self.source[start:end]
        self.assertNotIn("dataWithContentsOfFile", helper)
        self.assertIn("readDataOfLength:cap", helper)
        self.assertIn("closeFile", helper)

    def test_footprint_executes_success_failure_short_counts_and_cleanup(self):
        start = self.source.index("void odbgLogFootprint(const char *tag)")
        end = self.source.index("\n}\n", start) + 2
        helper = self.source[start:end]
        code = r'''#import <Foundation/Foundation.h>
#import <mach/mach.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
static int mode, frees;
static NSString *message;
static kern_return_t fake_info(task_name_t task, task_flavor_t flavor,
                               task_info_t info, mach_msg_type_number_t *count) {
    assert(task == 777);
    if (flavor == TASK_BASIC_INFO_64) {
        if (mode == 1) return KERN_FAILURE;
        struct task_basic_info_64 *bi=(void *)info;
        memset(bi,0,sizeof(*bi));bi->resident_size=mode==4 ? 0 : 1048576;
        *count=mode==2 ? TASK_BASIC_INFO_64_COUNT-1 : TASK_BASIC_INFO_64_COUNT;
    } else {
        assert(flavor == TASK_VM_INFO);
        if (mode == 3) return KERN_FAILURE;
        task_vm_info_data_t *vm=(void *)info;
        memset(vm,0,sizeof(*vm));vm->phys_footprint=mode==4 ? 0 : 2097152;
        *count=mode==2 ? TASK_VM_INFO_REV1_COUNT-1 : TASK_VM_INFO_REV1_COUNT;
    }
    return KERN_SUCCESS;
}
static kern_return_t fake_ports(task_t task,mach_port_name_array_t *names,
        mach_msg_type_number_t *nn,mach_port_type_array_t *types,mach_msg_type_number_t *tn) {
    assert(task == 777);
    if (mode==3) return KERN_FAILURE;
    *nn=*tn=2;*names=malloc(2*sizeof(**names));*types=malloc(2*sizeof(**types));
    return KERN_SUCCESS;
}
static kern_return_t fake_free(vm_map_t task,vm_address_t ptr,vm_size_t size) {
    assert(task==777 && ptr && size);frees++;free((void *)ptr);return KERN_SUCCESS;
}
static void applog(NSString *fmt,...) {
    va_list args;va_start(args,fmt);message=[[NSString alloc] initWithFormat:fmt arguments:args];va_end(args);
}
#undef mach_task_self
#define mach_task_self() ((mach_port_t)777)
#define task_info fake_info
#define mach_port_names fake_ports
#define vm_deallocate fake_free
HELPER
int main(void) { @autoreleasepool {
    mode=0;odbgLogFootprint("test");
    assert([message containsString:@"rss=1.0 MB"] && [message containsString:@"phys_footprint=2.0 MB"] && frees==2);
    mode=1;odbgLogFootprint("test");assert([message containsString:@"rss=unavailable"] && frees==4);
    mode=2;odbgLogFootprint("test");assert([message containsString:@"rss=unavailable"] && [message containsString:@"phys_footprint=unavailable"] && frees==6);
    mode=3;odbgLogFootprint("test");assert([message containsString:@"phys_footprint=unavailable"] && [message containsString:@"端口名=unavailable"] && frees==6);
    mode=4;odbgLogFootprint("test");assert([message containsString:@"rss=0.0 MB"] && [message containsString:@"phys_footprint=0.0 MB"] && frees==8);
}return 0;}
'''.replace("HELPER", helper)
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "memory"
            subprocess.run(["xcrun","clang","-x","objective-c","-fobjc-arc","-fblocks","-framework","Foundation","-","-o",str(binary)],input=code,text=True,check=True)
            subprocess.run([str(binary)],check=True)

    def test_footprint_logs_self_vm_info_and_unavailable_failures(self):
        start = self.source.index("void odbgLogFootprint(const char *tag)")
        end = self.source.index("\n}\n", start) + 2
        helper = self.source[start:end]
        self.assertIn("mach_task_self()", helper)
        self.assertIn("TASK_VM_INFO", helper)
        self.assertIn("TASK_VM_INFO_REV1_COUNT", helper)
        self.assertIn("vmInfo.phys_footprint", helper)
        self.assertIn('@"unavailable"', helper)
        self.assertIn("TASK_BASIC_INFO_64", helper)
        self.assertIn("mach_port_names", helper)


if __name__ == "__main__":
    unittest.main()
