import { NextResponse } from 'next/server';
import type { Prisma } from '@prisma/client';
import prisma from '@/lib/prisma';

export async function PATCH(request: Request, { params }: { params: { id: string } }) {
  try {
    const body = await request.json();
    const { name, description, price, category, stock, imageUrl, isAvailable } = body;

    const updatedData: Prisma.ProductUpdateInput = {};
    if (name !== undefined) updatedData.name = name;
    if (description !== undefined) updatedData.description = description;
    if (price !== undefined) updatedData.price = parseFloat(price);
    if (category !== undefined) updatedData.category = category;
    if (stock !== undefined) updatedData.stock = parseInt(stock);
    if (imageUrl !== undefined) updatedData.imageUrl = imageUrl;
    if (isAvailable !== undefined) updatedData.isAvailable = isAvailable;

    const product = await prisma.product.update({
      where: { id: params.id },
      data: updatedData,
    });

    return NextResponse.json(product);
  } catch (error) {
    console.error('Error updating product:', error);
    return NextResponse.json({ error: 'Failed to update product' }, { status: 500 });
  }
}

export async function DELETE(request: Request, { params }: { params: { id: string } }) {
  try {
    await prisma.product.delete({
      where: { id: params.id },
    });
    return NextResponse.json({ success: true });
  } catch (error) {
    console.error('Error deleting product:', error);
    return NextResponse.json({ error: 'Failed to delete product' }, { status: 500 });
  }
}
