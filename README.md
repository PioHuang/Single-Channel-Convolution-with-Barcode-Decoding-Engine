# Single-Channel Convolution Engine with Barcode Decoding

## Image Input
- A **64×64 grayscale image** is provided as input.
- Image pixels are streamed in **raster-scan order**.
- The image is **loaded once at the beginning** of execution.
- Input transfer follows a valid/ready handshake; input pauses when the core
  is not ready to accept data.

## Barcode Decoding
- A **Code 128-C barcode** is embedded in the **LSBs** of the input image.
- The barcode encodes convolution hyperparameters in the following order:
  - Kernel size **K = 3**
  - Stride size **S ∈ {1, 2}**
  - Dilation size **D ∈ {1, 2}**
- Decoded parameters are output **simultaneously**.
- If the decoded parameters are invalid, the configuration is rejected and
  all outputs are forced to zero.

## Convolution
- Performs **single-channel 2D convolution** on the input image.
- Uses a **3×3 kernel** with signed fixed-point weights.
- Supports stride and dilation as decoded from the barcode.
- Zero-padding is applied automatically based on dilation.
- Accumulation is performed in full precision, followed by rounding to the
  nearest integer and clamping to **[0, 255]**.

## Output
- For **stride = 1**, the output feature map size is **64×64**.
- For **stride = 2**, the output feature map size is **32×32**.
- Output data are written in raster-scan address space.
- Write order may be arbitrary, but no two outputs target the same address
  in the same cycle.
- A completion signal is asserted after all outputs are written.

## Timing Rules
- Inputs and outputs are fully synchronized to the system clock.
- Input and output valid signals are never asserted at the same time.
