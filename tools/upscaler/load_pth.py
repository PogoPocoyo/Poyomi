"""Reads a PyTorch .pth state dict into numpy arrays without torch."""
import pickle, zipfile, numpy as np, collections

DT = {"FloatStorage": np.float32, "HalfStorage": np.float16, "DoubleStorage": np.float64, "LongStorage": np.int64}

def load(path):
    zf = zipfile.ZipFile(path)
    names = zf.namelist()
    prefix = names[0].split("/")[0]
    class U(pickle.Unpickler):
        def find_class(self, mod, name):
            if mod == "torch._utils" and name == "_rebuild_tensor_v2":
                def rebuild(storage, offset, size, stride, *a):
                    arr = storage
                    if not size:
                        return arr[offset].copy()
                    itemstrides = [s * arr.itemsize for s in stride]
                    return np.lib.stride_tricks.as_strided(arr[offset:], shape=size, strides=itemstrides).copy()
                return rebuild
            if mod == "collections" and name == "OrderedDict":
                return collections.OrderedDict
            if mod == "torch" and name.endswith("Storage"):
                return name
            raise pickle.UnpicklingError(f"{mod}.{name}")
        def persistent_load(self, pid):
            _, stype, key, loc, numel = pid
            data = zf.read(f"{prefix}/data/{key}")
            return np.frombuffer(data, dtype=DT[stype])
    with zf.open(f"{prefix}/data.pkl") as f:
        return U(f).load()

if __name__ == "__main__":
    import sys
    sd = load(sys.argv[1])
    if "params" in sd: sd = sd["params"]
    for k, v in sd.items(): print(k, v.shape, v.dtype)
