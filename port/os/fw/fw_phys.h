/* physical-access layer - see fw_boot.s for the correctness argument */
#ifndef FW_PHYS_H
#define FW_PHYS_H
unsigned long long fw_phys_ld1(unsigned long long pa);
unsigned int       fw_phys_ld4(unsigned long long pa);
unsigned long long fw_phys_ld8(unsigned long long pa);
void fw_phys_st1(unsigned long long pa, unsigned long long v);
void fw_phys_st4(unsigned long long pa, unsigned long long v);
void fw_phys_st8(unsigned long long pa, unsigned long long v);
#endif
