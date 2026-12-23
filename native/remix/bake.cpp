#include <d3dcompiler.h>
#include <cstdio>
#include <wrl/client.h>
using Microsoft::WRL::ComPtr;
int main(){
    FILE* out=fopen("kernel.h","wb");
    if(!out) return 1;
    for(int i=0;i<3;++i){
        ComPtr<ID3DBlob> code,msg;
        const char* entry=i==2?"Wall":i?"Deposit":"Step";
        HRESULT hr=D3DCompileFromFile(i==2?L"wall.hlsl":i?L"deposit.hlsl":L"sim.generated.hlsl",nullptr,D3D_COMPILE_STANDARD_FILE_INCLUDE,entry,"cs_5_0",D3DCOMPILE_OPTIMIZATION_LEVEL3,0,&code,&msg);
        if(msg) printf("%s\n",(const char*)msg->GetBufferPointer());
        if(FAILED(hr))return 2;
        printf("%s %zu bytes\n",entry,code->GetBufferSize());
        fprintf(out,"static const unsigned char %sCode[]={\n",entry);
        for(size_t j=0;j<code->GetBufferSize();j++){
            fprintf(out,"%u,",((unsigned char*)code->GetBufferPointer())[j]);
            if(j%32==31) fputs("\n",out);
        }
        fputs("};\n",out);
    }
    fclose(out);
}
