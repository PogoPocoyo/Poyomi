// Bridges the Rust Aidoku source engine (engine) into Swift.
#ifndef Poyomi_Bridging_Header_h
#define Poyomi_Bridging_Header_h

typedef char *(*PoyomiHostCallback)(const char *input, void *context);

extern char *poyomi_engine_request(const char *input, PoyomiHostCallback callback, void *context);
extern void poyomi_engine_free(char *value);
extern void poyomi_engine_cancel(void);

#endif
