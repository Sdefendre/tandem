#pragma once
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <stdint.h>

NSString *TDString(const uint8_t *bytes, size_t length);
uint64_t TDReply(id value);
bool TDStopped(void);
void TDPump(double seconds);
void TDStop(void);
